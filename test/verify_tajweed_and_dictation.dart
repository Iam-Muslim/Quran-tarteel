import 'dart:io';
import 'dart:math';

import 'package:quran_tarteel/src/calibration.dart';
import 'package:quran_tarteel/src/config.dart';
import 'package:quran_tarteel/src/core_types.dart';
import 'package:quran_tarteel/src/dictation/sequencer.dart';
import 'package:quran_tarteel/src/dictation/word_matcher.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';
import 'package:quran_tarteel/src/reference/words_phonemes_loader.dart';
import 'package:quran_tarteel/src/tajweed/tajweed_engine.dart';

int _passed = 0;
int _failed = 0;
final List<String> _failures = [];

void check(String name, bool condition, [String? detail]) {
  if (condition) {
    _passed++;
  } else {
    _failed++;
    final msg = 'FAIL: $name${detail != null ? " -> $detail" : ""}';
    _failures.add(msg);
    stdout.writeln(msg);
  }
}

/// Converts a phonetic string into CTC-like tokens, keeping `aa`/`ii`/`uu` as
/// single tokens just like `v4_tokens.txt`.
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

class BuiltStream {
  final String text;
  final List<double> timestamps;
  final List<TokenNeuralAcoustics> acoustics;
  final List<int> charTokenIndices;
  final List<double> tokenDurations;
  final List<double> tokenStarts;
  final List<double> tokenEnds;

  BuiltStream({
    required this.text,
    required this.timestamps,
    required this.acoustics,
    required this.charTokenIndices,
    required this.tokenDurations,
    required this.tokenStarts,
    required this.tokenEnds,
  });
}

BuiltStream buildStream(
  List<String> tokens, {
  List<double>? durations,
  List<double>? gapsAfter,
  List<TokenNeuralAcoustics>? tokenAcoustics,
}) {
  final sb = StringBuffer();
  final timestamps = <double>[];
  final acoustics = <TokenNeuralAcoustics>[];
  final charTokenIndices = <int>[];
  final tokenDurations = <double>[];
  final tokenStarts = <double>[];
  final tokenEnds = <double>[];

  double t = 0.0;
  for (int i = 0; i < tokens.length; i++) {
    final tok = tokens[i];
    final dur = (durations != null && i < durations.length)
        ? durations[i]
        : (tok.length == 2 ? 0.30 : 0.08);
    final gap = (gapsAfter != null && i < gapsAfter.length) ? gapsAfter[i] : 0.0;
    final ac = (tokenAcoustics != null && i < tokenAcoustics.length)
        ? tokenAcoustics[i]
        : const TokenNeuralAcoustics(
            qalqalahScore: 0.85,
            isQalqalahComplete: true,
          );
    final start = t;
    final end = t + dur;
    tokenStarts.add(start);
    tokenEnds.add(end);
    tokenDurations.add(dur);
    sb.write(tok);
    for (int c = 0; c < tok.length; c++) {
      timestamps.add(end);
      acoustics.add(ac);
      charTokenIndices.add(i);
    }
    t = end + gap;
  }

  return BuiltStream(
    text: sb.toString(),
    timestamps: timestamps,
    acoustics: acoustics,
    charTokenIndices: charTokenIndices,
    tokenDurations: tokenDurations,
    tokenStarts: tokenStarts,
    tokenEnds: tokenEnds,
  );
}

List<int> calcBoundaries(List<String> words) {
  final b = <int>[0];
  int off = 0;
  for (final w in words) {
    off += w.length;
    b.add(off);
  }
  return b;
}

({DictationSequencer seq, List<IsolateEvent> events}) makeSequencer({
  required Map<int, List<ContinuousQuranWord>> repo,
  required int surah,
  int startGlobalWord = 0,
  bool isTajweed = true,
  TrackerConfig? config,
}) {
  final events = <IsolateEvent>[];
  final seq = DictationSequencer(events.add);
  final cfg = config ??
      TrackerConfig.general(
        tajweed: const TajweedConfig(qalqalahTau: 0.2646),
      );
  seq.updateConfig(cfg);
  final words = repo[surah]!;
  final phonemes = words.map((w) => w.phoneme).toList();
  seq.setSurahReference(
    SetSurahReferenceCommand(
      fullPhonemes: phonemes.join(''),
      boundaries: calcBoundaries(phonemes),
      isTajweed: isTajweed,
      startGlobalWord: startGlobalWord,
      surahNumber: surah,
      targetEpoch: 1,
      ayahs: words.map((w) => w.ayah).toList(),
      wordsInAyah: words.map((w) => w.wordInAyah).toList(),
      wordRules: words.map((w) => w.rules).toList(),
      charRuleClasses: words.expand((w) => w.charRuleClasses).toList(),
      wordForms: words.map((w) => w.alternateForms).toList(),
    ),
  );
  return (seq: seq, events: events);
}

void feedBuilt(
  DictationSequencer seq,
  BuiltStream s, {
  bool isFinal = false,
  bool speech = true,
  int segmentId = 1,
}) {
  seq.syncStream(
    SyncStreamCommand(
      asrText: s.text,
      timestamps: s.timestamps,
      isNewSegment: false,
      neuralAcoustics: s.acoustics,
      charTokenIndices: s.charTokenIndices,
      tokenDurations: s.tokenDurations,
      tokenStarts: s.tokenStarts,
      tokenEnds: s.tokenEnds,
      isFinal: isFinal,
      baseCharOffset: 0,
      segmentId: segmentId,
      speech: speech,
      isEmptyStateUpdate: false,
    ),
  );
}

int countCons(String s) => PhoneticSymbols.countConsonants(s, 0, s.length);

void runEarlyCommitAnalysis(Map<int, List<ContinuousQuranWord>> repo) {
  stdout.writeln('\n=== PART A: EARLY WORD COMMIT ANALYSIS ===');
  final matcher = QuranDictationMatcher();

  // Sample real words across Surah 1 & 2 (500 words).
  final sampleWords = <ContinuousQuranWord>[];
  sampleWords.addAll(repo[1]!);
  sampleWords.addAll(repo[2]!.take(471));

  // First, print detailed trace for selected long/tajweed words.
  final targets = <(int, int, int, String)>[
    (1, 2, 3, 'لعالمين'),
    (1, 5, 1, 'نستعين'),
    (1, 6, 2, 'المستقيم'),
    (1, 7, 8, 'الضالين'),
    (2, 25, 14, 'الصالحات'),
    (2, 1, 0, 'الم'),
    (114, 5, 1, 'يوسوس'),
  ];
  for (final (s, a, wIdx, label) in targets) {
    final words = repo[s]!;
    final match = words.where((w) => w.ayah == a && w.wordInAyah == wIdx);
    if (match.isEmpty) continue;
    final word = match.first;
    final p = word.phoneme;
    final totalCons = countCons(p);

    for (final mode in [
      MatchingStrictness.strict,
      MatchingStrictness.general,
    ]) {
      final cfg = TrackerConfig(matchingStrictness: mode);
      int? minLenWait0;
      int? minLenWait07;
      int? minLenWithNextCons;
      String? sampleAsr07;
      for (int len = 1; len <= p.length; len++) {
        final pref = p.substring(0, len);
        final ts = List<double>.generate(len, (i) => (i + 1) * 0.08);
        if (minLenWait0 == null) {
          final r = matcher.matchWord(
            asrText: pref,
            asrTimestamps: ts,
            fullPhonemes: p,
            refStart: 0,
            refEnd: p.length,
            config: cfg,
            isTajweed: true,
            speech: true,
          );
          if (r != null) minLenWait0 = len;
        }
        if (minLenWait07 == null) {
          final r = matcher.matchWord(
            asrText: pref,
            asrTimestamps: ts,
            fullPhonemes: p,
            refStart: 0,
            refEnd: p.length,
            config: cfg,
            isTajweed: true,
            speech: false,
          );
          if (r != null) {
            minLenWait07 = len;
            sampleAsr07 = r.cleanAsr;
          }
        }
        if (minLenWithNextCons == null) {
          // Next word starts with consonant `ب` (commits immediately!)
          final prefNext = '$prefب';
          final tsNext = List<double>.generate(prefNext.length, (i) => (i + 1) * 0.08);
          final r = matcher.matchWord(
            asrText: prefNext,
            asrTimestamps: tsNext,
            fullPhonemes: p,
            refStart: 0,
            refEnd: p.length,
            config: cfg,
            isTajweed: true,
            speech: true,
          );
          if (r != null) minLenWithNextCons = len;
        }
      }
      if (mode == MatchingStrictness.general) {
        final pct0 = minLenWait0 == null ? 'NEVER' : '${(minLenWait0 * 100 / p.length).toStringAsFixed(0)}% ($minLenWait0/${p.length})';
        final pct07 = minLenWait07 == null ? 'NEVER' : '${(minLenWait07 * 100 / p.length).toStringAsFixed(0)}% ($minLenWait07/${p.length}, cons=${countCons(sampleAsr07 ?? "")}/$totalCons, asr="$sampleAsr07")';
        final pctNext = minLenWithNextCons == null ? 'NEVER' : '${(minLenWithNextCons * 100 / p.length).toStringAsFixed(0)}% ($minLenWithNextCons/${p.length})';
        stdout.writeln(
          '  [$s:$a:$wIdx $label] ref="$p" (len=${p.length}, cons=$totalCons) '
          '| general: tail0=$pct0 | tail0.70=$pct07 | +nextCons(tail0)=$pctNext',
        );
      }
    }
  }

  // Aggregate stats across 500 words (refCons >= 3).
  for (final mode in [
    MatchingStrictness.strict,
    MatchingStrictness.general,
  ]) {
    final cfg = TrackerConfig(matchingStrictness: mode);
    double sumCharPct0 = 0, sumCharPct07 = 0, sumConsPct07 = 0, sumNextConsPct = 0;
    int count0 = 0, count07 = 0, countNext = 0;
    int lt60Count = 0;
    for (final w in sampleWords) {
      final p = w.phoneme;
      final refC = countCons(p);
      if (refC < 4) continue;
      bool found0 = false, found07 = false, foundNext = false;
      for (int len = 1; len <= p.length; len++) {
        final pref = p.substring(0, len);
        final ts = List<double>.generate(len, (i) => (i + 1) * 0.08);
        if (!found0) {
          final r = matcher.matchWord(
            asrText: pref,
            asrTimestamps: ts,
            fullPhonemes: p,
            refStart: 0,
            refEnd: p.length,
            config: cfg,
            speech: true,
          );
          if (r != null) {
            sumCharPct0 += len / p.length;
            count0++;
            found0 = true;
          }
        }
        if (!found07) {
          final r = matcher.matchWord(
            asrText: pref,
            asrTimestamps: ts,
            fullPhonemes: p,
            refStart: 0,
            refEnd: p.length,
            config: cfg,
            speech: false,
          );
          if (r != null) {
            sumCharPct07 += len / p.length;
            sumConsPct07 += countCons(r.cleanAsr) / refC;
            if (len / p.length <= 0.60) lt60Count++;
            count07++;
            found07 = true;
          }
        }
        if (!foundNext) {
          final prefNext = '$prefك'; // neutral unrelated consonant from next word
          final tsNext = List<double>.generate(prefNext.length, (i) => (i + 1) * 0.08);
          final r = matcher.matchWord(
            asrText: prefNext,
            asrTimestamps: tsNext,
            fullPhonemes: p,
            refStart: 0,
            refEnd: p.length,
            config: cfg,
            speech: true,
          );
          if (r != null) {
            sumNextConsPct += len / p.length;
            countNext++;
            foundNext = true;
          }
        }
        if (found0 && found07 && foundNext) break;
      }
    }
    stdout.writeln(
      '  MODE=${mode.name} (n=$count07 words with >=4 cons): '
      'avgMinCommit@tail0=${(sumCharPct0 * 100 / max(1, count0)).toStringAsFixed(1)}% | '
      'avgMinCommit@tail0.70=${(sumCharPct07 * 100 / max(1, count07)).toStringAsFixed(1)}% '
      '(cons=${(sumConsPct07 * 100 / max(1, count07)).toStringAsFixed(1)}%, <=60%: $lt60Count/$count07) | '
      'avgMinCommit@+nextCons(tail0)=${(sumNextConsPct * 100 / max(1, countNext)).toStringAsFixed(1)}%',
    );
  }

  // Test real streaming bug in sequencer: partial prefix with speech=false commits immediately!
  final fWords = repo[1]!;
  final alameenIdx = fWords.indexWhere((w) => w.ayah == 2 && w.wordInAyah == 3);
  final alameen = fWords[alameenIdx];
  final seqPack = makeSequencer(repo: repo, surah: 1, startGlobalWord: alameenIdx);
  // Emit only first half of لعaaلaمiiنa ("لعaaل") + speech=false (e.g. stopped mid-word).
  final partial = buildStream(tokenizePhonemes('لعaaل'));
  feedBuilt(seqPack.seq, partial, speech: false);
  final partialEvents = seqPack.events.whereType<WordVerdictEvent>().toList();
  stdout.writeln(
    '  STREAMING EARLY-COMMIT DEMO on 1:2:3 ref="${alameen.phoneme}": '
    'fed "لعaaل" (5/${alameen.phoneme.length} chars = 50%) with speech=false -> '
    'committed=${partialEvents.length} events: '
    '${partialEvents.map((e) => '${e.verdict.name} cleanAsr="${e.cleanAsr}" errs=${e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}(${x.expectedPh}->${x.predictedPh})").toList()}').toList()}',
  );
  // Now feed the rest of the word ("لعaaلaمiiنa") + next word ("ءaلرaحمaaنi").
  final full = buildStream(tokenizePhonemes('${alameen.phoneme}${fWords[alameenIdx + 1].phoneme}'));
  feedBuilt(seqPack.seq, full, isFinal: true);
  final allEvents = seqPack.events.whereType<WordVerdictEvent>().toList();
  stdout.writeln(
    '    After rest arrived -> total events=${allEvents.length}: '
    '${allEvents.map((e) => 'w=${e.wordId} ${e.surah}:${e.ayah}:${e.wordInAyah} ${e.verdict.name} cleanAsr="${e.cleanAsr}" errs=${e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}(${x.expectedPh}->${x.predictedPh})").toList()}').toList()}',
  );

  // Also test when a word has an inserted/next-word consonant while speech=true!
  final nastIdx = fWords.indexWhere((w) => w.ayah == 5 && w.wordInAyah == 3);
  if (nastIdx >= 0) {
    final nast = fWords[nastIdx];
    final seqPack2 = makeSequencer(repo: repo, surah: 1, startGlobalWord: nastIdx);
    final s2 = buildStream(tokenizePhonemes('نaستaعء')); // only 50% of نaستaعiiنu + next word 'ء'
    feedBuilt(seqPack2.seq, s2, speech: true);
    final ev2 = seqPack2.events.whereType<WordVerdictEvent>().toList();
    stdout.writeln(
      '  STREAMING SPEECH=TRUE EARLY-COMMIT DEMO on 1:5:3 ref="${nast.phoneme}": '
      'fed "نaستaعء" (speech=true) -> committed=${ev2.length} '
      '${ev2.map((e) => '${e.verdict.name} cleanAsr="${e.cleanAsr}" errs=${e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}(${x.expectedPh}->${x.predictedPh})").toList()}').toList()}',
    );
  }
}

void runTajweedSuite(Map<int, List<ContinuousQuranWord>> repo) {
  stdout.writeln('\n=== PART B: TAJWEED & DICTATION REAL-DATA TESTS ===');

  // Helper to locate a word in a surah.
  int findIdx(int surah, int ayah, int wordInAyah) {
    final words = repo[surah]!;
    return words.indexWhere((w) => w.ayah == ayah && w.wordInAyah == wordInAyah);
  }

  // 1. Canonical exact matches (1:1..1:7) using actual rule durations from repo metadata.
  {
    final fWords = repo[1]!;
    final tokens = <String>[];
    final durs = <double>[];
    final gaps = <double>[];
    for (final w in fWords) {
      int pos = 0;
      for (final t in tokenizePhonemes(w.phoneme)) {
        final cls = pos < w.charRuleClasses.length ? w.charRuleClasses[pos] : 0;
        final rule = (cls > 0 && cls - 1 < w.rules.length) ? w.rules[cls - 1] : null;
        tokens.add(t);
        if (rule != null && rule.ruleId == 6) {
          durs.add(1.0); // Madd Lazem
        } else if (rule != null && rule.ruleId >= 1 && rule.ruleId <= 7) {
          durs.add(0.50); // Madd Normal / Aared / etc.
        } else if (rule != null && (rule.ruleId == 9 || rule.ruleId == 10)) {
          durs.add(0.28); // Shaddah / Ghunnah
        } else {
          durs.add(0.08);
        }
        gaps.add(0.0);
        pos += t.length;
      }
    }
    final pack = makeSequencer(repo: repo, surah: 1);
    feedBuilt(pack.seq, buildStream(tokens, durations: durs, gapsAfter: gaps), isFinal: true);
    final evs = pack.events.whereType<WordVerdictEvent>().toList();
    check('1.1 Fatiha commits all ${fWords.length} words', evs.length == fWords.length, 'got ${evs.length}');
    final bad = evs.where((e) => e.verdict != WordEvaluationVerdict.correct).toList();
    check(
      '1.2 Fatiha canonical exact has 0 errors',
      bad.isEmpty,
      bad.map((e) => '${e.surah}:${e.ayah}:${e.wordInAyah} ${e.expectedPhonemes} ${e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}/${x.durationStatus?.name} ${x.expectedPh}->${x.predictedPh} dur=${x.actualDuration?.toStringAsFixed(2)}").toList()}').join('; '),
    );
  }

  // 2. Non-contiguous spans & tricky real words:
  //    1:2[3] لعaaلaمiiنa, 1:7[8] ضaaلiiن, 2:1[0] ءaلiفلaaمiiم, 111:1[4] وaتaب
  {
    const engine = TajweedEngine(
      config: TajweedConfig(qalqalahTau: 0.2646),
      recitationSpeed: RecitationSpeed.normal,
    );
    final w123 = repo[1]![findIdx(1, 2, 3)];
    final spans123 = engine.buildWordSpans(
      fullPhonemes: w123.phoneme,
      wordRefStart: 0,
      wordRefEnd: w123.phoneme.length,
      expectedWordRules: w123.rules,
      charRuleClasses: w123.charRuleClasses,
    );
    check(
      '2.1 1:2[3] spans cover full word',
      spans123.map((s) => s.refText).join('') == w123.phoneme,
      'ref=${w123.phoneme}, spans=${spans123.map((s) => "${s.refText}(${s.ruleType.name})").toList()}',
    );
    final maddSpans123 = spans123.where((s) => s.isMadd).toList();
    check(
      '2.2 1:2[3] finds 2 Madd spans (aa & ii)',
      maddSpans123.length == 2,
      'got ${maddSpans123.map((s) => "${s.refText}:${s.ruleType.name}").toList()}',
    );

    final w178 = repo[1]![findIdx(1, 7, 8)];
    final spans178 = engine.buildWordSpans(
      fullPhonemes: w178.phoneme,
      wordRefStart: 0,
      wordRefEnd: w178.phoneme.length,
      expectedWordRules: w178.rules,
      charRuleClasses: w178.charRuleClasses,
    );
    check(
      '2.3 1:7[8] ضaaلiiن has MaddLazem + Shaddah + MaddAared',
      spans178.any((s) => s.ruleType == TajweedRuleType.maddLazem) &&
          spans178.any((s) => s.ruleType == TajweedRuleType.shaddah) &&
          spans178.any((s) => s.ruleType == TajweedRuleType.maddAared),
      spans178.map((s) => '${s.refText}:${s.ruleType.name}').toList().toString(),
    );

    final w210 = repo[2]![findIdx(2, 1, 0)];
    final spans210 = engine.buildWordSpans(
      fullPhonemes: w210.phoneme,
      wordRefStart: 0,
      wordRefEnd: w210.phoneme.length,
      expectedWordRules: w210.rules,
      charRuleClasses: w210.charRuleClasses,
    );
    check(
      '2.4 2:1[0] الم spans cover full word & find MaddLazem',
      spans210.map((s) => s.refText).join('') == w210.phoneme &&
          spans210.where((s) => s.ruleType == TajweedRuleType.maddLazem).length >= 2,
      'ref=${w210.phoneme}, spans=${spans210.map((s) => "${s.refText}:${s.ruleType.name}").toList()}',
    );

    final w11114 = repo[111]![findIdx(111, 1, 4)];
    final spans111 = engine.buildWordSpans(
      fullPhonemes: w11114.phoneme,
      wordRefStart: 0,
      wordRefEnd: w11114.phoneme.length,
      expectedWordRules: w11114.rules,
      charRuleClasses: w11114.charRuleClasses,
    );
    final bSpan = spans111.firstWhere((s) => s.refText == 'ب');
    check(
      '2.5 111:1[4] وتب has Shaddah+Qalqalah combined on ب',
      bSpan.isShaddah && bSpan.isQalqalah && bSpan.qalqalahLevel == 2,
      'ref=${w11114.phoneme}, bSpan=${bSpan.ruleType.name} isSh=${bSpan.isShaddah} isQ=${bSpan.isQalqalah} lvl=${bSpan.qalqalahLevel}',
    );
  }

  // 3. `f` alternate forms: WITH r/c vs WITHOUT r/c.
  {
    ContinuousQuranWord? fWithRules;
    int sWith = 0;
    ContinuousQuranWord? fNoRules;
    int sNo = 0;
    for (int s = 1; s <= 114 && (fWithRules == null || fNoRules == null); s++) {
      for (final w in repo[s]!) {
        for (final alt in w.alternateForms) {
          if (fWithRules == null && alt.rules.isNotEmpty && alt.phoneme != w.phoneme) {
            fWithRules = w;
            sWith = s;
          }
          if (fNoRules == null &&
              alt.rules.isEmpty &&
              alt.charRuleClasses.every((c) => c == 0) &&
              alt.phoneme != w.phoneme &&
              !alt.phoneme.startsWith(w.phoneme) &&
              alt.phoneme.length >= 4 &&
              w.rules.any((r) => r.ruleId >= 1 && r.ruleId <= 7)) {
            fNoRules = w;
            sNo = s;
          }
        }
      }
    }
    if (fWithRules != null) {
      final alt = fWithRules.alternateForms.firstWhere((a) => a.rules.isNotEmpty && a.phoneme != fWithRules!.phoneme);
      final idx = repo[sWith]!.indexOf(fWithRules);
      final pack = makeSequencer(repo: repo, surah: sWith, startGlobalWord: idx);
      final toks = tokenizePhonemes(alt.phoneme);
      final durs = toks.map((t) => t.length == 2 ? 0.45 : 0.22).toList();
      feedBuilt(pack.seq, buildStream(toks, durations: durs), isFinal: true);
      final ev = pack.events.whereType<WordVerdictEvent>().first;
      check(
        '3.1 f-form with r/c matches & grades cleanly ($sWith:${fWithRules.ayah}:${fWithRules.wordInAyah} ${alt.phoneme})',
        ev.verdict == WordEvaluationVerdict.correct,
        'verdict=${ev.verdict.name} errs=${ev.tajweedErrors?.map((x) => "${x.errorType.name}/${x.expectedRule?.ruleType.name} ${x.expectedPh}->${x.predictedPh} dur=${x.actualDuration?.toStringAsFixed(2)}").toList()}',
      );
      // Now deliberately underhold a rule in the f-form if it has a Madd rule.
      final maddRule = alt.rules.where((r) => r.ruleId >= 1 && r.ruleId <= 6);
      if (maddRule.isNotEmpty) {
        final pack2 = makeSequencer(repo: repo, surah: sWith, startGlobalWord: idx);
        final shortDurs = toks.map((t) => t.length == 2 ? 0.05 : 0.22).toList();
        feedBuilt(pack2.seq, buildStream(toks, durations: shortDurs), isFinal: true);
        final ev2 = pack2.events.whereType<WordVerdictEvent>().first;
        check(
          '3.2 f-form with r/c catches underheld Madd',
          ev2.verdict == WordEvaluationVerdict.tajweedWarning &&
              (ev2.tajweedErrors?.any((e) => e.durationStatus == TajweedDurationStatus.underheld) ?? false),
          'verdict=${ev2.verdict.name} errs=${ev2.tajweedErrors?.map((x) => "${x.errorType.name}/${x.expectedRule?.ruleType.name}").toList()}',
        );
      }
    }
    if (fNoRules != null) {
      final alt = fNoRules.alternateForms.firstWhere(
        (a) => a.rules.isEmpty && a.charRuleClasses.every((c) => c == 0) && a.phoneme != fNoRules!.phoneme && !a.phoneme.startsWith(fNoRules.phoneme) && a.phoneme.length >= 4,
      );
      final idx = repo[sNo]!.indexOf(fNoRules);
      final pack = makeSequencer(repo: repo, surah: sNo, startGlobalWord: idx);
      final toks = tokenizePhonemes(alt.phoneme);
      final durs = toks.map((_) => 0.08).toList();
      feedBuilt(pack.seq, buildStream(toks, durations: durs), isFinal: true);
      final ev = pack.events.whereType<WordVerdictEvent>().first;
      check(
        '3.3 f-form without r/c matches without false Tajweed rule errors ($sNo:${fNoRules.ayah}:${fNoRules.wordInAyah} ${alt.phoneme})',
        ev.verdict == WordEvaluationVerdict.correct,
        'verdict=${ev.verdict.name} errs=${ev.tajweedErrors?.map((x) => "${x.errorType.name}/${x.expectedRule?.ruleType.name} ${x.expectedPh}->${x.predictedPh}").toList()}',
      );
      // Also check trailing-vowel f-form tie behavior on 2:2:6 (لiلمuتaقiiن vs لiلمuتaقiiنa).
      final w226Idx = findIdx(2, 2, 6);
      final w226Pack = makeSequencer(repo: repo, surah: 2, startGlobalWord: w226Idx);
      final w226Toks = tokenizePhonemes('لiلمuتaقiiنa');
      feedBuilt(w226Pack.seq, buildStream(w226Toks, durations: w226Toks.map((_) => 0.08).toList()), isFinal: true);
      final w226Ev = w226Pack.events.whereType<WordVerdictEvent>().first;
      stdout.writeln(
        '  INFO 2:2:6 tie check: fed "لiلمuتaقiiنa" (unmarked f-form) -> cleanAsr="${w226Ev.cleanAsr}" '
        'errs=${w226Ev.tajweedErrors?.map((x) => "${x.expectedRule?.ruleType.name}:${x.expectedPh}").toList()}',
      );
      check(
        '3.4 2:2:6 tie-breaker selects full vowel-ending f-form لiلمuتaقiiنa',
        w226Ev.cleanAsr == 'لiلمuتaقiiنa',
        'got cleanAsr="${w226Ev.cleanAsr}"',
      );
    }
  }

  // 4. Omitting letters / vowels & terminal drop allowed.
  {
    const engine = TajweedEngine(
      config: TajweedConfig(qalqalahTau: 0.2646),
      recitationSpeed: RecitationSpeed.normal,
    );
    // Mid-word vowel drop -> tashkeel/delete.
    final midDrop = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'بi',
        baseChar: 'ب',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      ),
      predText: 'ب',
      spanDuration: 0.08,
      wordRefEnd: 6,
    );
    check(
      '4.1 Mid-word vowel drop -> tashkeel/delete',
      midDrop.length == 1 &&
          midDrop.first.errorType == ErrorCategory.tashkeel &&
          midDrop.first.speechErrorType == SpeechErrorType.delete,
      midDrop.map((e) => '${e.errorType.name}/${e.speechErrorType.name}').toList().toString(),
    );

    // Terminal vowel drop -> allowed (no error).
    final endDrop = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 4,
        refEnd: 6,
        refText: 'مa',
        baseChar: 'م',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      ),
      predText: 'م',
      spanDuration: 0.08,
      wordRefEnd: 6,
    );
    check('4.2 Terminal vowel drop is allowed', endDrop.isEmpty, endDrop.toString());

    // Missing consonant on plain span -> normal/delete.
    final consDel = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'مa',
        baseChar: 'م',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      ),
      predText: '',
      spanDuration: 0.0,
      wordRefEnd: 6,
    );
    check(
      '4.3 Missing consonant -> normal/delete',
      consDel.length == 1 &&
          consDel.first.errorType == ErrorCategory.normal &&
          consDel.first.speechErrorType == SpeechErrorType.delete,
      consDel.toString(),
    );

    // Missing Madd span -> tajweed/delete + underheld.
    final maddDel = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 4,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(ruleType: TajweedRuleType.maddNormal, ruleId: 1, goldenLen: 2),
      ),
      predText: '',
      spanDuration: 0.0,
      wordRefEnd: 8,
    );
    check(
      '4.4 Missing Madd -> tajweed/delete underheld',
      maddDel.length == 1 &&
          maddDel.first.errorType == ErrorCategory.tajweed &&
          maddDel.first.speechErrorType == SpeechErrorType.delete &&
          maddDel.first.durationStatus == TajweedDurationStatus.underheld,
      maddDel.toString(),
    );
  }

  // 5. Tashkeel swap & sameMaddVowelOnly & plain a->aa.
  {
    const engine = TajweedEngine(
      config: TajweedConfig(qalqalahTau: 0.2646),
      recitationSpeed: RecitationSpeed.normal,
    );
    // Madd aa->a with valid duration: NO tashkeel error!
    final aaToAValid = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 4,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(ruleType: TajweedRuleType.maddNormal, ruleId: 1, goldenLen: 2),
      ),
      predText: 'a',
      spanDuration: 0.25,
      wordRefEnd: 8,
    );
    check('5.1 Madd aa->a (valid dur) has no tashkeel error', aaToAValid.isEmpty, aaToAValid.toString());

    // Madd aa->a with short duration: ONLY duration underheld, NO duplicate tashkeel!
    final aaToAShort = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 4,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(ruleType: TajweedRuleType.maddNormal, ruleId: 1, goldenLen: 2),
      ),
      predText: 'a',
      spanDuration: 0.08,
      wordRefEnd: 8,
    );
    check(
      '5.2 Madd aa->a (short dur) emits ONLY duration underheld',
      aaToAShort.length == 1 &&
          aaToAShort.first.errorType == ErrorCategory.tajweed &&
          aaToAShort.first.durationStatus == TajweedDurationStatus.underheld,
      aaToAShort.map((e) => '${e.errorType.name}/${e.speechErrorType.name}').toList().toString(),
    );

    // Madd aa->i: emits tashkeel/replace!
    final aaToI = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 4,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(ruleType: TajweedRuleType.maddNormal, ruleId: 1, goldenLen: 2),
      ),
      predText: 'i',
      spanDuration: 0.25,
      wordRefEnd: 8,
    );
    check(
      '5.3 Madd aa->i emits tashkeel/replace',
      aaToI.any((e) => e.errorType == ErrorCategory.tashkeel && e.speechErrorType == SpeechErrorType.replace),
      aaToI.toString(),
    );

    // Madd aa->ii: emits tashkeel/replace!
    final aaToIi = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 4,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(ruleType: TajweedRuleType.maddNormal, ruleId: 1, goldenLen: 2),
      ),
      predText: 'ii',
      spanDuration: 0.25,
      wordRefEnd: 8,
    );
    check(
      '5.4 Madd aa->ii emits tashkeel/replace',
      aaToIi.any((e) => e.errorType == ErrorCategory.tashkeel && e.speechErrorType == SpeechErrorType.replace),
      aaToIi.toString(),
    );

    // Plain a->aa: emits tashkeel/replace!
    final plainAToAa = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'بa',
        baseChar: 'ب',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      ),
      predText: 'بaa',
      spanDuration: 0.20,
      wordRefEnd: 8,
    );
    check(
      '5.5 Plain بa->بaa emits tashkeel/replace',
      plainAToAa.any((e) => e.errorType == ErrorCategory.tashkeel && e.speechErrorType == SpeechErrorType.replace),
      plainAToAa.toString(),
    );

    // Madd Leen outlier 2:61[29] خaيرu -> ي -> يi emits tashkeel/replace.
    final leenExtraVowel = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 3,
        refText: 'ي',
        baseChar: 'ي',
        ruleType: TajweedRuleType.maddLeen,
        rule: MaddRule(ruleType: TajweedRuleType.maddLeen, ruleId: 7, goldenLen: 4),
      ),
      predText: 'يi',
      spanDuration: 0.45,
      wordRefEnd: 5,
    );
    check(
      '5.6 Madd Leen ي->يi emits tashkeel/replace',
      leenExtraVowel.any((e) => e.errorType == ErrorCategory.tashkeel && e.speechErrorType == SpeechErrorType.replace),
      leenExtraVowel.toString(),
    );

    // Madd Leen ي->و emits ONLY normal/replace (no duration error).
    final leenSwap = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 3,
        refText: 'ي',
        baseChar: 'ي',
        ruleType: TajweedRuleType.maddLeen,
        rule: MaddRule(ruleType: TajweedRuleType.maddLeen, ruleId: 7, goldenLen: 4),
      ),
      predText: 'و',
      spanDuration: 0.05,
      wordRefEnd: 5,
    );
    check(
      '5.7 Madd Leen ي->و returns ONLY normal/replace (skips duration)',
      leenSwap.length == 1 &&
          leenSwap.first.errorType == ErrorCategory.normal &&
          leenSwap.first.speechErrorType == SpeechErrorType.replace,
      leenSwap.map((e) => '${e.errorType.name}/${e.speechErrorType.name}').toList().toString(),
    );
  }

  // 6. CTC repeats vs vowel-separated repeats & letter swap early-return PER SPAN ONLY.
  {
    const engine = TajweedEngine(
      config: TajweedConfig(qalqalahTau: 0.2646),
      recitationSpeed: RecitationSpeed.normal,
    );
    // CTC repeat تت collapses to ت (valid).
    final ctcRepeat = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'تa',
        baseChar: 'ت',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      ),
      predText: 'تتa',
      spanDuration: 0.08,
      wordRefEnd: 6,
    );
    check('6.1 CTC repeat تتa collapses to تa (valid)', ctcRepeat.isEmpty, ctcRepeat.toString());

    // Vowel-separated تaت stays تت (caught as insert when ref is تa).
    final realRepeat = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'تa',
        baseChar: 'ت',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      ),
      predText: 'تaتa',
      spanDuration: 0.08,
      wordRefEnd: 6,
    );
    check(
      '6.2 Vowel-separated تaتa vs تa caught as normal/insert',
      realRepeat.length == 1 &&
          realRepeat.first.errorType == ErrorCategory.normal &&
          realRepeat.first.speechErrorType == SpeechErrorType.insert,
      realRepeat.map((e) => '${e.errorType.name}/${e.speechErrorType.name}').toList().toString(),
    );

    // Multi-error per word: swap م->ن AND underhold ii Madd on 1:2:3!
    // (Note: fed with trailing `a`, so f-form `لعaaلaمiiنa` wins where `ii` is maddNormal.)
    final w123Idx = findIdx(1, 2, 3);
    final pack = makeSequencer(repo: repo, surah: 1, startGlobalWord: w123Idx);
    // Swap م->ن AND shorten ii to 0.05s AND leave aa valid at 0.30s.
    final toks = ['ل', 'ع', 'aa', 'ل', 'a', 'ن', 'ii', 'ن', 'a'];
    final durs = [0.08, 0.08, 0.30, 0.08, 0.08, 0.08, 0.05, 0.08, 0.08];
    feedBuilt(pack.seq, buildStream(toks, durations: durs), isFinal: true);
    final ev = pack.events.whereType<WordVerdictEvent>().first;
    final errs = ev.tajweedErrors ?? const [];
    check(
      '6.3 Multi-error word: swap م->ن AND underhold ii BOTH reported (f-form maddNormal)',
      errs.any((e) => e.errorType == ErrorCategory.normal && e.speechErrorType == SpeechErrorType.replace) &&
          errs.any((e) => e.errorType == ErrorCategory.tajweed && e.expectedRule?.ruleType == TajweedRuleType.maddNormal),
      errs.map((e) => '${e.errorType.name}/${e.speechErrorType.name}/${e.expectedRule?.ruleType.name} ${e.expectedPh}->${e.predictedPh}').toList().toString(),
    );

    // Multi-error on canonical 1:2:3 (no trailing `a`): ii is maddAared!
    final packC = makeSequencer(repo: repo, surah: 1, startGlobalWord: w123Idx);
    final toksC = ['ل', 'ع', 'aa', 'ل', 'a', 'ن', 'ii', 'ن'];
    final dursC = [0.08, 0.08, 0.30, 0.08, 0.08, 0.08, 0.05, 0.08];
    feedBuilt(packC.seq, buildStream(toksC, durations: dursC), isFinal: true);
    final evC = packC.events.whereType<WordVerdictEvent>().first;
    final errsC = evC.tajweedErrors ?? const [];
    check(
      '6.3b Multi-error canonical 1:2:3: swap م->ن AND underhold ii (maddAared) BOTH reported',
      errsC.any((e) => e.errorType == ErrorCategory.normal && e.speechErrorType == SpeechErrorType.replace) &&
          errsC.any((e) => e.errorType == ErrorCategory.tajweed && e.expectedRule?.ruleType == TajweedRuleType.maddAared),
      errsC.map((e) => '${e.errorType.name}/${e.speechErrorType.name}/${e.expectedRule?.ruleType.name} ${e.expectedPh}->${e.predictedPh}').toList().toString(),
    );

    // Swapped letter on a Shaddah span: ONLY normal/replace for THAT span, NOT Shaddah duration!
    final swapShaddah = engine.evaluateSpan(
      span: const PhoneticSpan(
        refStart: 0,
        refEnd: 1,
        refText: 'ن',
        baseChar: 'ن',
        ruleType: TajweedRuleType.ghunnah,
        rule: MushaddadGhunnahRule(2),
      ),
      predText: 'م',
      spanDuration: 0.02,
      wordRefEnd: 5,
    );
    check(
      '6.4 Swapped Ghunnah ن->م returns ONLY normal/replace (no duration)',
      swapShaddah.length == 1 && swapShaddah.first.errorType == ErrorCategory.normal,
      swapShaddah.map((e) => '${e.errorType.name}/${e.speechErrorType.name}').toList().toString(),
    );
  }

  // 7. Durations & SpanDurationCalculator edge cases.
  {
    // Multi-char aa token sharing same charTokenIndices counted ONCE.
    final aaDur = SpanDurationCalculator.measure(
      span: const PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(ruleType: TajweedRuleType.maddNormal, ruleId: 1, goldenLen: 2),
      ),
      touchedTokens: {1}, // single token `aa`
      wordRefEnd: 6,
      tokenDurations: [0.08, 0.25, 0.08],
      tokenStarts: [0.0, 0.08, 0.33],
      tokenEnds: [0.08, 0.33, 0.41],
      trackingTimestamps: [0.08, 0.33, 0.41],
    );
    check('7.1 Single aa token measured once (0.25s)', (aaDur! - 0.25).abs() < 1e-6, 'got $aaDur');

    // Word-end Waqf pause returns null.
    final pauseDur = SpanDurationCalculator.measure(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 4,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(ruleType: TajweedRuleType.maddNormal, ruleId: 1, goldenLen: 2),
      ),
      touchedTokens: {1},
      wordRefEnd: 4,
      tokenDurations: [0.08, 0.10],
      tokenStarts: [0.0, 0.08],
      tokenEnds: [0.08, 0.18],
      trackingTimestamps: [0.08, 0.18],
      nextTokenStart: 2.0, // > 1.25s pause
    );
    check('7.2 Word-end Waqf pause returns null duration', pauseDur == null, 'got $pauseDur');

    // Live word-end frontier with no next token returns null.
    final frontierDur = SpanDurationCalculator.measure(
      span: const PhoneticSpan(
        refStart: 2,
        refEnd: 4,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(ruleType: TajweedRuleType.maddNormal, ruleId: 1, goldenLen: 2),
      ),
      touchedTokens: {1},
      wordRefEnd: 4,
      tokenDurations: [0.08, 0.06],
      tokenStarts: [0.0, 0.08],
      tokenEnds: [0.08, 0.14],
      trackingTimestamps: [0.08, 0.14],
    );
    check('7.3 Live word-end frontier returns null duration', frontierDur == null, 'got $frontierDur');

    // Adjacent Madd + Shaddah gap proportional split.
    final gapDur = SpanDurationCalculator.measure(
      span: const PhoneticSpan(
        refStart: 1,
        refEnd: 3,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddLazem,
        rule: MaddRule(ruleType: TajweedRuleType.maddLazem, ruleId: 6, goldenLen: 6),
      ),
      nextSpan: const PhoneticSpan(
        refStart: 3,
        refEnd: 4,
        refText: 'ل',
        baseChar: 'ل',
        ruleType: TajweedRuleType.shaddah,
        rule: ShaddahRule(),
      ),
      touchedTokens: {1},
      wordRefEnd: 6,
      tokenDurations: [0.08, 0.20, 0.10],
      tokenStarts: [0.0, 0.08, 1.28], // 1.0s blank gap between tok1 & tok2
      tokenEnds: [0.08, 0.28, 1.38],
      trackingTimestamps: [0.08, 0.28, 1.38],
    );
    // MaddLazem normal target=0.90, Shaddah normal target=0.22 -> share = 1.0 * (0.90 / 1.12) = 0.8036
    final expected = 0.20 + 1.0 * (0.90 / (0.90 + 0.22));
    check(
      '7.4 Adjacent MaddLazem+Shaddah proportional gap split',
      gapDur != null && (gapDur - expected).abs() < 1e-4,
      'got=$gapDur expected=$expected',
    );
  }

  // 8. Qalqalah checks (score < tau, >= tau, abstain incomplete, abstain gap, null tau throws, 111:1[4] with checkShaddah=false).
  {
    final logs = <String>[];
    final engine = TajweedEngine(
      config: const TajweedConfig(qalqalahTau: 0.2646),
      recitationSpeed: RecitationSpeed.normal,
      onDebugLog: logs.add,
    );
    const qSpan = PhoneticSpan(
      refStart: 2,
      refEnd: 3,
      refText: 'ق',
      baseChar: 'ق',
      ruleType: TajweedRuleType.qalqalah,
      rule: QalqalahRule(1),
      isQalqalah: true,
      qalqalahLevel: 1,
    );
    final failQ = engine.evaluateSpan(
      span: qSpan,
      predText: 'ق',
      spanDuration: 0.08,
      spanAcoustics: const TokenNeuralAcoustics(qalqalahScore: 0.20, isQalqalahComplete: true),
      wordRefEnd: 5,
    );
    check(
      '8.1 Qalqalah score < tau fails',
      failQ.length == 1 && failQ.first.expectedRule?.ruleType == TajweedRuleType.qalqalah,
      failQ.toString(),
    );

    final passQ = engine.evaluateSpan(
      span: qSpan,
      predText: 'ق',
      spanDuration: 0.08,
      spanAcoustics: const TokenNeuralAcoustics(qalqalahScore: 0.80, isQalqalahComplete: true),
      wordRefEnd: 5,
    );
    check('8.2 Qalqalah score >= tau passes', passQ.isEmpty, passQ.toString());

    logs.clear();
    final incQ = engine.evaluateSpan(
      span: qSpan,
      predText: 'ق',
      spanDuration: 0.08,
      spanAcoustics: const TokenNeuralAcoustics(qalqalahScore: 0.10, isQalqalahComplete: false),
      wordRefEnd: 5,
    );
    check('8.3 Qalqalah incomplete abstains silently with log', incQ.isEmpty && logs.isNotEmpty, 'errs=$incQ logs=$logs');

    logs.clear();
    final gapQ = engine.evaluateSpan(
      span: qSpan,
      predText: 'ق',
      spanDuration: 0.08,
      spanAcoustics: const TokenNeuralAcoustics(qalqalahScore: 0.10, isQalqalahComplete: true, hasQalqalahGap: true),
      wordRefEnd: 5,
    );
    check('8.4 Qalqalah gap abstains silently with log', gapQ.isEmpty && logs.isNotEmpty, 'errs=$gapQ logs=$logs');

    bool threwMissingTau = false;
    try {
      const TajweedEngine(config: TajweedConfig(qalqalahTau: null)).evaluateSpan(
        span: qSpan,
        predText: 'ق',
        spanDuration: 0.08,
        spanAcoustics: const TokenNeuralAcoustics(qalqalahScore: 0.80, isQalqalahComplete: true),
        wordRefEnd: 5,
      );
    } on QuranTarteelException catch (e) {
      threwMissingTau = e.code == QuranTarteelErrorCode.missingCalibrationThreshold;
    }
    check('8.5 Qalqalah with null tau throws missingCalibrationThreshold', threwMissingTau);

    // 111:1[4] وتب missing ب with checkShaddah: false emits QalqalahRule (not ShaddahRule).
    final bDel = const TajweedEngine(
      config: TajweedConfig(checkShaddah: false, checkQalqalah: true, qalqalahTau: 0.2646),
    ).evaluateSpan(
      span: const PhoneticSpan(
        refStart: 4,
        refEnd: 5,
        refText: 'ب',
        baseChar: 'ب',
        ruleType: TajweedRuleType.shaddah,
        rule: ShaddahRule(),
        isQalqalah: true,
        qalqalahLevel: 2,
      ),
      predText: '',
      spanDuration: 0.0,
      wordRefEnd: 5,
    );
    check(
      '8.6 111:1[4] missing ب with checkShaddah=false emits QalqalahRule',
      bDel.length == 1 && bDel.first.expectedRule is QalqalahRule,
      bDel.map((e) => '${e.expectedRule?.runtimeType}').toList().toString(),
    );

    // Qalqalah suppressed at Wasl when followed immediately by vowel.
    final waslSpans = engine.buildWordSpans(
      fullPhonemes: 'قa',
      wordRefStart: 0,
      wordRefEnd: 2,
      expectedWordRules: const [WordTajweedRule(ruleId: 8, goldenLen: 1, qalqalahExpected: 1)],
      charRuleClasses: const [1, 0],
    );
    check('8.7 Qalqalah suppressed when followed by vowel', !waslSpans.first.isQalqalah);

    // 8.8 Calibration schema: reads contexts.<ctx>.qalqalah.{tau,preset_tau},
    // ignores legacy contexts.<ctx>.sites.qalqalah.{tau,thresholds}.
    const newSchemaJson = '''
{
  "default_context": "c16_l64",
  "default_preset": "balanced",
  "contexts": {
    "c16_l64": {
      "qalqalah": {
        "status": "experimental",
        "tau": 0.2646,
        "preset_tau": {"strict": 0.2646, "balanced": 0.2646}
      }
    }
  }
}''';
    const legacySchemaJson = '''
{
  "default_context": "c16_l64",
  "default_preset": "balanced",
  "contexts": {
    "c16_l64": {
      "sites": {
        "qalqalah": {
          "status": "validated",
          "tau": 0.433,
          "thresholds": {"balanced": 0.433}
        }
      }
    }
  }
}''';
    const offSchemaJson = '''
{
  "default_context": "c16_l64",
  "default_preset": "balanced",
  "contexts": {
    "c16_l64": {
      "qalqalah": {
        "status": "off",
        "tau": 0.2646,
        "preset_tau": {"balanced": 0.2646}
      }
    }
  }
}''';
    check(
      '8.8 CalibrationProfile reads contexts.<ctx>.qalqalah.preset_tau',
      CalibrationProfile.tryParseJson(newSchemaJson)?.resolvedQalqalahTau('balanced') == 0.2646 &&
          CalibrationProfile.tryParseJson(newSchemaJson)?.resolvedQalqalahTau('strict') == 0.2646,
      'profile=${CalibrationProfile.tryParseJson(newSchemaJson)?.qalqalahTau}',
    );
    check(
      '8.9 Old sites.qalqalah/thresholds schema returns null (no fallback)',
      CalibrationProfile.tryParseJson(legacySchemaJson)?.resolvedQalqalahTau('balanced') == null,
    );
    check(
      '8.10 qalqalah status=off returns null',
      CalibrationProfile.tryParseJson(offSchemaJson)?.resolvedQalqalahTau() == null,
    );

    // 8.11-8.15 Streaming multi-chunk Qalqalah hold on Surah 112:1[3] (ءaحaد).
    final qOnlyCfg = TrackerConfig.general(
      tajweed: const TajweedConfig(
        checkMadd: false,
        checkGhunnah: false,
        checkShaddah: false,
        checkQalqalah: true,
        checkTashkeel: false,
        checkLetterSwap: false,
        qalqalahTau: 0.2646,
      ),
    );
    final idx1123 = findIdx(112, 1, 3);
    final toks1123 = tokenizePhonemes(repo[112]![idx1123].phoneme);
    List<TokenNeuralAcoustics> qAcoustics(TokenNeuralAcoustics lastAc) => [
          for (int i = 0; i < toks1123.length; i++)
            i == toks1123.length - 1
                ? lastAc
                : const TokenNeuralAcoustics(isQalqalahComplete: true, qalqalahScore: 0.9),
        ];

    // 8.11 & 8.12: Holds on incomplete chunk, grades fail on next chunk.
    final qFailPack = makeSequencer(
      repo: repo,
      surah: 112,
      startGlobalWord: idx1123,
      config: qOnlyCfg,
    );
    feedBuilt(
      qFailPack.seq,
      buildStream(
        toks1123,
        tokenAcoustics: qAcoustics(const TokenNeuralAcoustics(
          qalqalahScore: null,
          isQalqalahComplete: false,
          hasQalqalahGap: false,
        )),
      ),
      isFinal: false,
      speech: true,
    );
    check(
      '8.11 Streaming Qalqalah holds word while window is incomplete (speech=true)',
      qFailPack.events.whereType<WordVerdictEvent>().isEmpty,
      'events=${qFailPack.events.length}',
    );
    feedBuilt(
      qFailPack.seq,
      buildStream(
        toks1123,
        tokenAcoustics: qAcoustics(const TokenNeuralAcoustics(
          qalqalahScore: 0.12,
          isQalqalahComplete: true,
          hasQalqalahGap: false,
        )),
      ),
      isFinal: false,
      speech: true,
    );
    final qFailEv = qFailPack.events.whereType<WordVerdictEvent>().toList();
    check(
      '8.12 Next chunk completes Qalqalah window and flags tajweedWarning',
      qFailEv.length == 1 &&
          qFailEv.first.verdict == WordEvaluationVerdict.tajweedWarning &&
          (qFailEv.first.tajweedErrors?.any(
                (e) => e.expectedRule?.ruleType == TajweedRuleType.qalqalah,
              ) ??
              false),
      'events=${qFailEv.map((e) => e.verdict).toList()}',
    );

    // 8.13: Next chunk completes Qalqalah window and passes when score >= tau.
    final qPassPack = makeSequencer(
      repo: repo,
      surah: 112,
      startGlobalWord: idx1123,
      config: qOnlyCfg,
    );
    feedBuilt(
      qPassPack.seq,
      buildStream(
        toks1123,
        tokenAcoustics: qAcoustics(const TokenNeuralAcoustics(
          isQalqalahComplete: false,
          hasQalqalahGap: false,
        )),
      ),
      isFinal: false,
      speech: true,
    );
    feedBuilt(
      qPassPack.seq,
      buildStream(
        toks1123,
        tokenAcoustics: qAcoustics(const TokenNeuralAcoustics(
          qalqalahScore: 0.80,
          isQalqalahComplete: true,
        )),
      ),
      isFinal: false,
      speech: true,
    );
    final qPassEv = qPassPack.events.whereType<WordVerdictEvent>().toList();
    check(
      '8.13 Next chunk with score >= tau commits correct',
      qPassEv.length == 1 && qPassEv.first.verdict == WordEvaluationVerdict.correct,
      'events=${qPassEv.map((e) => e.verdict).toList()}',
    );

    // 8.14: Does not hang when hasQalqalahGap=true, speech=false, or isFinal=true.
    final qGapPack = makeSequencer(
      repo: repo,
      surah: 112,
      startGlobalWord: idx1123,
      config: qOnlyCfg,
    );
    feedBuilt(
      qGapPack.seq,
      buildStream(
        toks1123,
        tokenAcoustics: qAcoustics(const TokenNeuralAcoustics(
          isQalqalahComplete: false,
          hasQalqalahGap: true,
        )),
      ),
      isFinal: false,
      speech: true,
    );
    final qPausePack = makeSequencer(
      repo: repo,
      surah: 112,
      startGlobalWord: idx1123,
      config: qOnlyCfg,
    );
    feedBuilt(
      qPausePack.seq,
      buildStream(
        toks1123,
        tokenAcoustics: qAcoustics(const TokenNeuralAcoustics(
          isQalqalahComplete: false,
          hasQalqalahGap: false,
        )),
      ),
      isFinal: false,
      speech: false,
    );
    final qFinalPack = makeSequencer(
      repo: repo,
      surah: 112,
      startGlobalWord: idx1123,
      config: qOnlyCfg,
    );
    feedBuilt(
      qFinalPack.seq,
      buildStream(
        toks1123,
        tokenAcoustics: qAcoustics(const TokenNeuralAcoustics(
          isQalqalahComplete: false,
          hasQalqalahGap: false,
        )),
      ),
      isFinal: true,
      speech: true,
    );
    check(
      '8.14 Gap, speech=false, and isFinal=true commit immediately without hanging',
      qGapPack.events.whereType<WordVerdictEvent>().length == 1 &&
          qPausePack.events.whereType<WordVerdictEvent>().length == 1 &&
          qFinalPack.events.whereType<WordVerdictEvent>().length == 1,
      'gap=${qGapPack.events.whereType<WordVerdictEvent>().length} '
      'pause=${qPausePack.events.whereType<WordVerdictEvent>().length} '
      'final=${qFinalPack.events.whereType<WordVerdictEvent>().length}',
    );

    // 8.15: checkQalqalah=false commits immediately even when incomplete.
    final qOffPack = makeSequencer(
      repo: repo,
      surah: 112,
      startGlobalWord: idx1123,
      config: TrackerConfig.general(
        tajweed: const TajweedConfig(checkQalqalah: false),
      ),
    );
    feedBuilt(
      qOffPack.seq,
      buildStream(
        toks1123,
        tokenAcoustics: qAcoustics(const TokenNeuralAcoustics(
          isQalqalahComplete: false,
          hasQalqalahGap: false,
        )),
      ),
      isFinal: false,
      speech: true,
    );
    check(
      '8.15 checkQalqalah=false commits immediately without waiting',
      qOffPack.events.whereType<WordVerdictEvent>().length == 1,
    );
  }

  // 9. Duplicate-span deduplication check (two separate Madd Normal `aa` spans in one word!).
  {
    ContinuousQuranWord? dupWord;
    int dupSurah = 0;
    for (int s = 1; s <= 114 && dupWord == null; s++) {
      for (final w in repo[s]!) {
        final spans = const TajweedEngine(
          config: TajweedConfig(qalqalahTau: 0.2646),
        ).buildWordSpans(
          fullPhonemes: w.phoneme,
          wordRefStart: 0,
          wordRefEnd: w.phoneme.length,
          expectedWordRules: w.rules,
          charRuleClasses: w.charRuleClasses,
        );
        final maddNormalAa = spans
            .where((sp) => sp.ruleType == TajweedRuleType.maddNormal && sp.refText == 'aa')
            .toList();
        if (maddNormalAa.length >= 2) {
          dupWord = w;
          dupSurah = s;
          break;
        }
      }
    }
    if (dupWord != null) {
      final idx = repo[dupSurah]!.indexOf(dupWord);
      final nextWord = repo[dupSurah]![idx + 1];
      final pack = makeSequencer(repo: repo, surah: dupSurah, startGlobalWord: idx);
      final toks = [...tokenizePhonemes(dupWord.phoneme), ...tokenizePhonemes(nextWord.phoneme)];
      final durs = toks.map((t) => t == 'aa' ? 0.05 : 0.08).toList();
      feedBuilt(pack.seq, buildStream(toks, durations: durs), isFinal: true);
      final ev = pack.events.whereType<WordVerdictEvent>().firstWhere((e) => e.wordId == idx);
      final aaErrs = (ev.tajweedErrors ?? const [])
          .where((e) => e.expectedRule?.ruleType == TajweedRuleType.maddNormal && e.expectedPh == 'aa')
          .toList();
      stdout.writeln(
        '  DEDUP CHECK ($dupSurah:${dupWord.ayah}:${dupWord.wordInAyah} "${dupWord.phoneme}"): '
        '2 underheld MaddNormal `aa` spans -> returned ${aaErrs.length} error(s)',
      );
      check(
        '9.1 Two separate MaddNormal `aa` spans both reported ($dupSurah:${dupWord.ayah}:${dupWord.wordInAyah})',
        aaErrs.length == 2,
        'got ${aaErrs.length}',
      );
    }
  }

  // 10. Fast-reciting next-word boundary tests (no stealing from coming word).
  {
    final matcher = QuranDictationMatcher();
    const cfg10 = TrackerConfig(
      matchingStrictness: MatchingStrictness.general,
    );

    // 10.1 Idgham boundary 2:10[1] canon="قuلuuبiهi" f="قuلuuبiهiم" next="مaرaضuں".
    final w2101 = repo[2]![findIdx(2, 10, 1)];
    final w2102 = repo[2]![findIdx(2, 10, 2)];
    final idghamInput = '${w2101.phoneme}${w2102.phoneme}';
    final idghamRes = VariantWordMatcher.matchWithForms(
      matcher: matcher,
      fullPhonemes: w2101.phoneme,
      surahWordForms: [w2101.alternateForms],
      config: const TrackerConfig(
        matchingStrictness: MatchingStrictness.general,
      ),
      isTajweed: true,
      wordIndex: 0,
      asrText: idghamInput,
      asrTimestamps: List<double>.generate(idghamInput.length, (i) => i * 0.05),
      asrAcoustics: const [],
      refStart: 0,
      refEnd: w2101.phoneme.length,
    );
    check(
      '10.1 Idgham 2:10[1] does not steal م from next word مaرaضuں',
      idghamRes != null &&
          idghamRes.result.tokensConsumed == w2101.phoneme.length &&
          idghamRes.variantForm == null,
      'consumed=${idghamRes?.result.tokensConsumed} expected=${w2101.phoneme.length} variant=${idghamRes?.variantForm}',
    );

    // 10.2 Vowel-suffix f-form 2:2[6] + next word ءaلaذiiنa consumes trailing `a`, keeps `ء`.
    final w226 = repo[2]![findIdx(2, 2, 6)];
    final w230 = repo[2]![findIdx(2, 3, 0)];
    final vInput = 'لiلمuتaقiiنa${w230.phoneme}';
    final vRes = VariantWordMatcher.matchWithForms(
      matcher: matcher,
      fullPhonemes: w226.phoneme,
      surahWordForms: [w226.alternateForms],
      config: const TrackerConfig(
        matchingStrictness: MatchingStrictness.general,
      ),
      isTajweed: true,
      wordIndex: 0,
      asrText: vInput,
      asrTimestamps: List<double>.generate(vInput.length, (i) => i * 0.05),
      asrAcoustics: const [],
      refStart: 0,
      refEnd: w226.phoneme.length,
    );
    check(
      '10.2 2:2[6] + next word consumes trailing `a` without stealing `ء`',
      vRes != null &&
          vRes.result.cleanAsr == 'لiلمuتaقiiنa' &&
          vInput.substring(vRes.result.tokensConsumed) == w230.phoneme,
      'cleanAsr=${vRes?.result.cleanAsr} rest=${vRes == null ? "null" : vInput.substring(vRes.result.tokensConsumed)}',
    );

    // 10.3 Dropped final consonant in fast reciting (refCons >= 3, diff next cons) never steals next word.
    int checked = 0;
    int stolen = 0;
    for (final s in [1, 2, 112, 113, 114]) {
      final words = repo[s]!;
      for (int i = 0; i < words.length - 1; i++) {
        final w0 = words[i].phoneme;
        final w1 = words[i + 1].phoneme;
        if (w0.length < 3 || w1.isEmpty) continue;
        final lastC = w0.codeUnitAt(w0.length - 1);
        if (PhoneticSymbols.isVowelChar(lastC)) continue;
        if (countCons(w0) < 3) continue;
        if (w1.codeUnitAt(0) == lastC) continue; // truly identical phoneme boundary
        checked++;
        final trunc = w0.substring(0, w0.length - 1);
        final input = '$trunc$w1';
        final res = matcher.matchWord(
          asrText: input,
          asrTimestamps: List<double>.generate(input.length, (k) => k * 0.05),
          fullPhonemes: w0,
          refStart: 0,
          refEnd: w0.length,
          config: cfg10,
        );
        if (res != null && res.tokensConsumed > trunc.length) stolen++;
      }
    }
    check(
      '10.3 Dropped last consonant (refCons>=3, diff next cons) steals 0/$checked next words',
      stolen == 0 && checked > 0,
      'stolen=$stolen/$checked',
    );

    // 10.4 Full S1/S2/S112-114 VariantWordMatcher sweep on Idgham pairs (exact canon+w1).
    int vChecked = 0;
    int vStolen = 0;
    for (final s in [1, 2, 112, 113, 114]) {
      final words = repo[s]!;
      for (int i = 0; i < words.length - 1; i++) {
        final w0 = words[i];
        final w1 = words[i + 1];
        if (w0.alternateForms.isEmpty) continue;
        final input = '${w0.phoneme}${w1.phoneme}';
        final res = VariantWordMatcher.matchWithForms(
          matcher: matcher,
          fullPhonemes: w0.phoneme,
          surahWordForms: [w0.alternateForms],
          config: const TrackerConfig(
            matchingStrictness: MatchingStrictness.general,
          ),
          isTajweed: true,
          wordIndex: 0,
          asrText: input,
          asrTimestamps: List<double>.generate(input.length, (k) => k * 0.05),
          asrAcoustics: const [],
          refStart: 0,
          refEnd: w0.phoneme.length,
        );
        vChecked++;
        if (res != null && res.result.tokensConsumed > w0.phoneme.length) {
          vStolen++;
          stdout.writeln(
            '  STEAL $s:${w0.ayah}:${w0.wordInAyah}: canon="${w0.phoneme}" '
            'consumed=${res.result.tokensConsumed} variant="${res.variantForm}" next="${w1.phoneme}"',
          );
        }
      }
    }
    check(
      '10.4 VariantWordMatcher exact canon+w1 steals 0/$vChecked next words',
      vStolen == 0 && vChecked > 0,
      'stolen=$vStolen/$vChecked',
    );
  }

  // 11. Waiting-guard integrity (never drop spoken last consonant to bypass waitingTrailingPhoneme).
  {
    final matcher = QuranDictationMatcher();
    const cfg = TrackerConfig(matchingStrictness: MatchingStrictness.general);

    // 11.1 مiنهaa while speech=true holds on "مiنه" and "مiنهa", commits on full "مiنهaa".
    final r111a = matcher.matchWord(
      asrText: 'مiنه',
      asrTimestamps: [0.08, 0.16, 0.24, 0.32],
      fullPhonemes: 'مiنهaa',
      refStart: 0,
      refEnd: 6,
      config: cfg,
      speech: true,
    );
    final r111b = matcher.matchWord(
      asrText: 'مiنهa',
      asrTimestamps: [0.08, 0.16, 0.24, 0.32, 0.40],
      fullPhonemes: 'مiنهaa',
      refStart: 0,
      refEnd: 6,
      config: cfg,
      speech: true,
    );
    final r111c = matcher.matchWord(
      asrText: 'مiنهaa',
      asrTimestamps: [0.08, 0.16, 0.24, 0.32, 0.40, 0.48],
      fullPhonemes: 'مiنهaa',
      refStart: 0,
      refEnd: 6,
      config: cfg,
      speech: true,
    );
    check(
      '11.1 مiنهaa holds on مiنه / مiنهa (speech=true) and commits on مiنهaa',
      r111a == null && r111b == null && r111c?.cleanAsr == 'مiنهaa',
      'a=${r111a?.cleanAsr} b=${r111b?.cleanAsr} c=${r111c?.cleanAsr}',
    );

    // 11.2 بiسمi fed "بiسم" holds when speech=true, commits "بiسم" (not "بiس") when speech=false.
    final r112a = matcher.matchWord(
      asrText: 'بiسم',
      asrTimestamps: [0.08, 0.16, 0.24, 0.32],
      fullPhonemes: 'بiسمi',
      refStart: 0,
      refEnd: 5,
      config: cfg,
      speech: true,
    );
    final r112b = matcher.matchWord(
      asrText: 'بiسم',
      asrTimestamps: [0.08, 0.16, 0.24, 0.32],
      fullPhonemes: 'بiسمi',
      refStart: 0,
      refEnd: 5,
      config: cfg,
      speech: false,
    );
    check(
      '11.2 بiسمi holds on بiسم (speech=true) and commits بiسم (speech=false)',
      r112a == null && r112b?.cleanAsr == 'بiسم',
      'a=${r112a?.cleanAsr} b=${r112b?.cleanAsr}',
    );

    // 11.3 Full Surah 1 & 2 sweep (6,146 words) in general while speech=true.
    int totalWords = 0;
    int tail0DroppedLastChar = 0;
    int tail0MissingVow = 0;
    int tail0MissingCons = 0;
    for (final s in [1, 2]) {
      for (final w in repo[s]!) {
        totalWords++;
        final p = w.phoneme;
        if (p.length >= 2) {
          final rDrop = matcher.matchWord(
            asrText: p.substring(0, p.length - 1),
            asrTimestamps: List<double>.generate(p.length - 1, (i) => (i + 1) * 0.08),
            fullPhonemes: p,
            refStart: 0,
            refEnd: p.length,
            config: cfg,
            speech: true,
          );
          if (rDrop != null) tail0DroppedLastChar++;
        }
        for (int len = 1; len < p.length; len++) {
          final rPref = matcher.matchWord(
            asrText: p.substring(0, len),
            asrTimestamps: List<double>.generate(len, (i) => (i + 1) * 0.08),
            fullPhonemes: p,
            refStart: 0,
            refEnd: p.length,
            config: cfg,
            speech: true,
          );
          if (rPref != null) {
            final rem = p.substring(len);
            if (PhoneticSymbols.hasConsonant(rem, 0, rem.length)) {
              tail0MissingCons++;
            } else {
              tail0MissingVow++;
            }
            break;
          }
        }
      }
    }
    stdout.writeln(
      '  FULL S1+S2 EARLY CHECK (general, speech=true, n=$totalWords): '
      'droppedLastChar=$tail0DroppedLastChar, missingVow=$tail0MissingVow, missingCons=$tail0MissingCons',
    );
    check(
      '11.3 S1+S2 (speech=true) dropped last char commits 0/$totalWords',
      tail0DroppedLastChar == 0 && tail0MissingVow == 0,
      'dropped=$tail0DroppedLastChar missingVow=$tail0MissingVow',
    );

    // 11.4 Real dropped-letter behavior: final consonant vs final vowel (no isFinal needed).
    final nastIdx = findIdx(1, 5, 3);
    final nast = repo[1]![nastIdx];
    final nextAfterNast = repo[1]![nastIdx + 1];
    // (a) Dropped final cons while still speaking (speech=true, isFinal=false) -> HELD.
    final rDropConsLive = matcher.matchWord(
      asrText: nast.phoneme.substring(0, nast.phoneme.length - 1),
      asrTimestamps: List<double>.generate(nast.phoneme.length - 1, (i) => (i + 1) * 0.08),
      fullPhonemes: nast.phoneme,
      refStart: 0,
      refEnd: nast.phoneme.length,
      config: cfg,
      speech: true,
    );
    // (b) Dropped final cons + pause (speech=false, isFinal=false) -> COMMITS without isFinal, flags normal/delete.
    final packPause = makeSequencer(repo: repo, surah: 1, startGlobalWord: nastIdx);
    feedBuilt(
      packPause.seq,
      buildStream(tokenizePhonemes(nast.phoneme.substring(0, nast.phoneme.length - 1))),
      speech: false,
    );
    final evPause = packPause.events.whereType<WordVerdictEvent>().toList();
    // (c) Dropped final cons + next word starts -> COMMITS immediately without stealing `ء`.
    final packNext = makeSequencer(repo: repo, surah: 1, startGlobalWord: nastIdx);
    final nextStr = '${nast.phoneme.substring(0, nast.phoneme.length - 1)}${nextAfterNast.phoneme}';
    feedBuilt(packNext.seq, buildStream(tokenizePhonemes(nextStr)));
    final evNext = packNext.events.whereType<WordVerdictEvent>().where((e) => e.wordId == nastIdx).toList();
    check(
      '11.4 Dropped final consonant holds while speech=true, commits on speech=false (isFinal=false) or next word without stealing',
      rDropConsLive == null &&
          evPause.length == 1 &&
          (evPause.first.tajweedErrors?.any((e) => e.errorType == ErrorCategory.normal && e.speechErrorType == SpeechErrorType.delete) ?? false) &&
          evNext.length == 1 &&
          evNext.first.cleanAsr == nast.phoneme.substring(0, nast.phoneme.length - 1),
      'live=${rDropConsLive?.cleanAsr} pause=${evPause.map((e) => e.cleanAsr).toList()} next=${evNext.map((e) => e.cleanAsr).toList()}',
    );

    // (d) Dropped final vowel + pause (speech=false) -> COMMITS cleanly as correct.
    final nabIdx = findIdx(1, 5, 1);
    final nab = repo[1]![nabIdx];
    final packVow = makeSequencer(repo: repo, surah: 1, startGlobalWord: nabIdx);
    feedBuilt(
      packVow.seq,
      buildStream(tokenizePhonemes(nab.phoneme.substring(0, nab.phoneme.length - 1))),
      speech: false,
    );
    final evVow = packVow.events.whereType<WordVerdictEvent>().toList();
    check(
      '11.5 Dropped final vowel commits cleanly as correct when speech=false',
      evVow.length == 1 && evVow.first.verdict == WordEvaluationVerdict.correct,
      'evs=${evVow.map((e) => "${e.verdict.name}:${e.cleanAsr}").toList()}',
    );

    // 11.6 Shared-prefix skipped word (1:1:1 `ءaللaهi` skipped before `ءaلرaحمaaنi ءaلرaحiiمi`) in general.
    final s1w0 = repo[1]![findIdx(1, 1, 0)].phoneme;
    final s1w2 = repo[1]![findIdx(1, 1, 2)].phoneme;
    final s1w3 = repo[1]![findIdx(1, 1, 3)].phoneme;
    final packSkip = makeSequencer(repo: repo, surah: 1, startGlobalWord: findIdx(1, 1, 0));
    feedBuilt(packSkip.seq, buildStream(tokenizePhonemes('$s1w0$s1w2$s1w3')));
    final evSkip = packSkip.events.whereType<WordVerdictEvent>().toList();
    check(
      '11.6 Skipped word sharing prefix is marked skipped without stealing next word in general',
      evSkip.length == 4 &&
          evSkip[0].verdict == WordEvaluationVerdict.correct &&
          evSkip[1].verdict == WordEvaluationVerdict.skipped &&
          evSkip[2].cleanAsr == s1w2 &&
          evSkip[3].cleanAsr == s1w3,
      'evs=${evSkip.map((e) => "w${e.wordId}:${e.verdict.name}:${e.cleanAsr}").toList()}',
    );

    // 11.7 Mid-word inserted consonant and vowel are reported by TajweedEngine.
    final rahmanIdx = findIdx(1, 1, 2);
    final rahmanPh = repo[1]![rahmanIdx].phoneme;
    final rahmanIns = '${rahmanPh.substring(0, 4)}خ${rahmanPh.substring(4)}';
    final packConsIns = makeSequencer(repo: repo, surah: 1, startGlobalWord: rahmanIdx);
    feedBuilt(packConsIns.seq, buildStream(tokenizePhonemes(rahmanIns)));
    final evConsIns = packConsIns.events.whereType<WordVerdictEvent>().toList();
    final nastIns = '${nast.phoneme.substring(0, 3)}a${nast.phoneme.substring(3)}';
    final packVowIns = makeSequencer(repo: repo, surah: 1, startGlobalWord: nastIdx);
    feedBuilt(packVowIns.seq, buildStream(tokenizePhonemes(nastIns)));
    final evVowIns = packVowIns.events.whereType<WordVerdictEvent>().toList();
    check(
      '11.7 Mid-word inserted consonant flags normal/insert and inserted vowel flags tashkeel/replace',
      evConsIns.length == 1 &&
          (evConsIns.first.tajweedErrors?.any((e) => e.errorType == ErrorCategory.normal && e.speechErrorType == SpeechErrorType.insert) ?? false) &&
          evVowIns.length == 1 &&
          (evVowIns.first.tajweedErrors?.any((e) => e.errorType == ErrorCategory.tashkeel && e.speechErrorType == SpeechErrorType.replace) ?? false),
      'rahman="$rahmanPh" ins="$rahmanIns" consIns=${evConsIns.map((e) => e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}").toList()).toList()} '
      'nast="${nast.phoneme}" vowIns=${evVowIns.map((e) => e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}").toList()).toList()}',
    );

    // 11.8 Mid-word consonant swap is NOT skipped when followed by next words.
    final w5_4 = repo[1]![nastIdx + 1].phoneme;
    final w5_5 = repo[1]![nastIdx + 2].phoneme;
    final packSwap = makeSequencer(repo: repo, surah: 1, startGlobalWord: nastIdx);
    feedBuilt(packSwap.seq, buildStream(tokenizePhonemes('نaصتaعiiن$w5_4$w5_5')));
    final evSwap = packSwap.events.whereType<WordVerdictEvent>().toList();
    check(
      '11.8 Mid-word consonant swap commits as replace (never falsely skipped)',
      evSwap.isNotEmpty &&
          evSwap.first.wordId == nastIdx &&
          (evSwap.first.tajweedErrors?.any((e) => e.errorType == ErrorCategory.normal && e.speechErrorType == SpeechErrorType.replace) ?? false),
      'evs=${evSwap.map((e) => "w${e.wordId}:${e.verdict.name}:${e.cleanAsr}").toList()}',
    );

    // 11.9 Shorter waqf alt form must NOT bypass primary waitingTrailingPhoneme while speech=true.
    final lasahir = repo[26]![findIdx(26, 34, 5)];
    final r119Wait = VariantWordMatcher.matchWithForms(
      matcher: matcher,
      fullPhonemes: lasahir.phoneme,
      surahWordForms: [lasahir.alternateForms],
      config: cfg,
      isTajweed: false,
      wordIndex: 0,
      asrText: 'لaسaaحiر',
      asrTimestamps: List<double>.generate(8, (i) => (i + 1) * 0.08),
      asrAcoustics: const [],
      refStart: 0,
      refEnd: lasahir.phoneme.length,
      speech: true,
    );
    final String? r119WaitReason = matcher.lastRejectReason;
    final r119Wasl = VariantWordMatcher.matchWithForms(
      matcher: matcher,
      fullPhonemes: lasahir.phoneme,
      surahWordForms: [lasahir.alternateForms],
      config: cfg,
      isTajweed: false,
      wordIndex: 0,
      asrText: 'لaسaaحiرuن',
      asrTimestamps: List<double>.generate(10, (i) => (i + 1) * 0.08),
      asrAcoustics: const [],
      refStart: 0,
      refEnd: lasahir.phoneme.length,
      speech: true,
    );
    final r119Waqf = VariantWordMatcher.matchWithForms(
      matcher: matcher,
      fullPhonemes: lasahir.phoneme,
      surahWordForms: [lasahir.alternateForms],
      config: cfg,
      isTajweed: false,
      wordIndex: 0,
      asrText: 'لaسaaحiر',
      asrTimestamps: List<double>.generate(8, (i) => (i + 1) * 0.08),
      asrAcoustics: const [],
      refStart: 0,
      refEnd: lasahir.phoneme.length,
      speech: false,
    );
    check(
      '11.9 26:34:5 لaسaaحiرuن holds on waqf prefix while speech=true, matches primary on wasl, waqf on speech=false',
      r119Wait == null &&
          r119WaitReason == 'waitingTrailingPhoneme' &&
          r119Wasl != null &&
          r119Wasl.variantForm == null &&
          r119Wasl.result.cleanAsr == 'لaسaaحiرuن' &&
          r119Waqf != null &&
          r119Waqf.variantForm == 'لaسaaحiر',
      'wait=$r119Wait reason=$r119WaitReason wasl=${r119Wasl?.result.cleanAsr}(${r119Wasl?.variantForm}) waqf=${r119Waqf?.result.cleanAsr}(${r119Waqf?.variantForm})',
    );

    // 11.10 Final tashkeel swap (short vowel, Madd vowel, and vowel-dropped alt form) is caught via DP.
    final qalaIdx = findIdx(26, 30, 0);
    final qalaNext = repo[26]![qalaIdx + 1].phoneme;
    final packEndSwap = makeSequencer(repo: repo, surah: 26, startGlobalWord: qalaIdx);
    feedBuilt(packEndSwap.seq, buildStream(tokenizePhonemes('قaaلu$qalaNext')));
    final evEndSwap = packEndSwap.events.whereType<WordVerdictEvent>().toList();

    final qaluIdx = findIdx(26, 36, 0);
    final packMaddSwap = makeSequencer(repo: repo, surah: 26, startGlobalWord: qaluIdx);
    feedBuilt(packMaddSwap.seq, buildStream(tokenizePhonemes('قaaلii')), speech: false);
    final evMaddSwap = packMaddSwap.events.whereType<WordVerdictEvent>().toList();

    final hawlahuIdx = findIdx(26, 34, 2);
    final packWaqfFormSwap = makeSequencer(repo: repo, surah: 26, startGlobalWord: hawlahuIdx);
    feedBuilt(packWaqfFormSwap.seq, buildStream(tokenizePhonemes('حaولaهi')), speech: false);
    final evWaqfFormSwap = packWaqfFormSwap.events.whereType<WordVerdictEvent>().toList();

    final packRealWaqf = makeSequencer(repo: repo, surah: 26, startGlobalWord: hawlahuIdx);
    feedBuilt(packRealWaqf.seq, buildStream(tokenizePhonemes('حaولaه')), speech: false);
    final evRealWaqf = packRealWaqf.events.whereType<WordVerdictEvent>().toList();

    check(
      '11.10 Final tashkeel swap is caught (short, Madd, and word with waqf alt form) while real waqf stays valid',
      evEndSwap.length == 2 &&
          evEndSwap[0].cleanAsr == 'قaaلu' &&
          (evEndSwap[0].tajweedErrors?.any((e) => e.errorType == ErrorCategory.tashkeel && e.speechErrorType == SpeechErrorType.replace) ?? false) &&
          evEndSwap[1].cleanAsr == qalaNext &&
          evMaddSwap.length == 1 &&
          evMaddSwap[0].cleanAsr == 'قaaلii' &&
          (evMaddSwap[0].tajweedErrors?.any((e) => e.errorType == ErrorCategory.tashkeel && e.speechErrorType == SpeechErrorType.replace) ?? false) &&
          evWaqfFormSwap.length == 1 &&
          evWaqfFormSwap[0].cleanAsr == 'حaولaهi' &&
          (evWaqfFormSwap[0].tajweedErrors?.any((e) => e.errorType == ErrorCategory.tashkeel && e.speechErrorType == SpeechErrorType.replace) ?? false) &&
          evRealWaqf.length == 1 &&
          evRealWaqf[0].verdict == WordEvaluationVerdict.correct,
      'end=${evEndSwap.map((e) => "${e.cleanAsr}:${e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}").toList()}").toList()} '
      'madd=${evMaddSwap.map((e) => "${e.cleanAsr}:${e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}").toList()}").toList()} '
      'waqfSwap=${evWaqfFormSwap.map((e) => "${e.cleanAsr}:${e.tajweedErrors?.map((x) => "${x.errorType.name}/${x.speechErrorType.name}").toList()}").toList()} '
      'realWaqf=${evRealWaqf.map((e) => "${e.verdict.name}:${e.cleanAsr}").toList()}',
    );
  }
}

Future<void> main() async {
  final jsonStr = await File('assets/words_phonemes.json').readAsString();
  final parsed = WordsPhonemesLoader.parseJsonString(jsonStr);
  final repo = <int, List<ContinuousQuranWord>>{};
  for (int sIdx = 0; sIdx < parsed.length; sIdx++) {
    final surahNum = sIdx + 1;
    final list = <ContinuousQuranWord>[];
    int gIdx = 0;
    for (final v in parsed[sIdx]) {
      for (int wIdx = 0; wIdx < v.phonemeWords.length; wIdx++) {
        list.add(ContinuousQuranWord(
          globalIndex: gIdx++,
          surah: surahNum,
          ayah: v.ayah,
          wordInAyah: wIdx,
          phoneme: v.phonemeWords[wIdx],
          rules: wIdx < v.wordRules.length ? v.wordRules[wIdx] : const [],
          charRuleClasses: wIdx < v.wordCharClasses.length ? v.wordCharClasses[wIdx] : const [],
          alternateForms: wIdx < v.wordForms.length ? v.wordForms[wIdx] : const [],
        ));
      }
    }
    repo[surahNum] = list;
  }
  stdout.writeln('Loaded ${parsed.length} surahs successfully.');

  runEarlyCommitAnalysis(repo);
  runTajweedSuite(repo);

  stdout.writeln('\n=== SUMMARY ===');
  stdout.writeln('Passed: $_passed | Failed: $_failed');
  if (_failures.isNotEmpty) {
    exitCode = 1;
  }
}
