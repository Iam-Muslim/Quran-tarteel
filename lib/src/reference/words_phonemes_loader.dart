// lib/src/reference/words_phonemes_loader.dart
// Strict parser and immutable data models for `words_phonemes.json`.

import 'dart:convert';

import '../core_types.dart';

/// Deterministic Tajweed rule specification attached to characters within a word.
class WordTajweedRule {
  /// Rule taxonomy ID (`1..7`: Madd, `8`: Qalqalah, `9`: Shaddah, `10`: Ghunnah).
  final int ruleId;

  /// Canonical holding length in harakat (`1, 2, 4, 6`).
  final num goldenLen;

  /// Whether Qalqalah burst evaluation applies to this rule site.
  final bool hasQalqalah;

  /// Expected Ghunnah nasalization code (`0`: none, `2`: mushaddad, `3`: ikhfaa/iqlab, `4`: idgham).
  final int ghunnaExpected;

  /// Expected Qalqalah level (`0`: none, `1`: sughra, `2`: kubra).
  final int qalqalahExpected;

  const WordTajweedRule({
    required this.ruleId,
    required this.goldenLen,
    this.hasQalqalah = false,
    this.ghunnaExpected = 0,
    this.qalqalahExpected = 0,
  });
}

/// Composed phonetic word paired with per-character rule classes and valid pronunciation variants.
class ComposedWord {
  final String phoneme;
  final List<int> charRuleClasses;
  final List<WordTajweedRule> rules;
  final List<String> alternateForms;

  const ComposedWord({
    required this.phoneme,
    required this.charRuleClasses,
    required this.rules,
    this.alternateForms = const [],
  });
}

/// Complete composed phonetic reference and Tajweed rule metadata for a Quran verse.
class QuranVerse {
  final int surah;
  final int ayah;
  final String textPhoneme;
  final List<String> phonemeWords;
  final List<List<WordTajweedRule>> wordRules;
  final List<List<int>> wordCharClasses;
  final List<List<String>> wordForms;

  int get wordCount => phonemeWords.length;

  const QuranVerse({
    required this.surah,
    required this.ayah,
    required this.textPhoneme,
    required this.phonemeWords,
    this.wordRules = const [],
    this.wordCharClasses = const [],
    this.wordForms = const [],
  });
}

/// Continuous Surah-indexed word entry used by streaming DTW word alignment.
class ContinuousQuranWord {
  final int globalIndex;
  final int surah;
  final int ayah;
  final int wordInAyah;
  final String phoneme;
  final List<WordTajweedRule> rules;
  final List<int> charRuleClasses;
  final List<String> alternateForms;

  const ContinuousQuranWord({
    required this.globalIndex,
    required this.surah,
    required this.ayah,
    required this.wordInAyah,
    required this.phoneme,
    this.rules = const [],
    this.charRuleClasses = const [],
    this.alternateForms = const [],
  });
}

/// Strict decoder for `words_phonemes.json` (`{"$surah:$ayah": [...]}`).
abstract final class WordsPhonemesLoader {
  static const Map<int, int> _goldenLenByRuleId = {
    1: 2, // Madd Normal
    2: 4, // Madd Monfasel
    3: 4, // Madd Mottasel
    4: 4, // Madd Mottasel Pause
    5: 4, // Madd Aared
    6: 6, // Madd Lazem
    7: 2, // Madd Leen
    8: 1, // Qalqalah
    9: 1, // Shaddah
    10: 2, // Ghunnah
  };

  /// Decodes raw JSON text into surah-grouped verses (`1..surahCount`, each `1..ayahCount`).
  /// Throws [QuranTarteelException] (`invalidReferenceData`) on malformed JSON or schema violations.
  static List<List<QuranVerse>> parseJsonString(String jsonString) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonString);
    } on Object catch (e) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'Invalid words_phonemes.json: $e',
      );
    }

    if (decoded is! Map) {
      throw const QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'words_phonemes.json root must be a JSON object',
      );
    }

    return parseJsonMap(decoded);
  }

  /// Validates and parses an already-decoded `"$surah:$ayah"` map into contiguous surah lists.
  static List<List<QuranVerse>> parseJsonMap(Map<dynamic, dynamic> rawMap) {
    if (rawMap.isEmpty) {
      throw const QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'words_phonemes.json map must not be empty',
      );
    }

    final Map<int, Map<int, QuranVerse>> bySurah = {};

    for (final entry in rawMap.entries) {
      final key = entry.key;
      if (key is! String) {
        throw const QuranTarteelException(
          QuranTarteelErrorCode.invalidReferenceData,
          'Verse keys must be "surah:ayah" strings',
        );
      }

      final (surah, ayah) = _parseVerseKey(key);
      final rawWords = entry.value;
      if (rawWords is! List) {
        throw QuranTarteelException(
          QuranTarteelErrorCode.invalidReferenceData,
          'Verse "$key" value must be a list of word entries',
        );
      }

      final verse = _parseVerse(surah, ayah, key, rawWords);
      final surahMap = bySurah.putIfAbsent(surah, () => <int, QuranVerse>{});
      if (surahMap.containsKey(ayah)) {
        throw QuranTarteelException(
          QuranTarteelErrorCode.invalidReferenceData,
          'Duplicate verse key "$key"',
        );
      }
      surahMap[ayah] = verse;
    }

    final int maxSurah = bySurah.length;
    final List<List<QuranVerse>> surahs = List<List<QuranVerse>>.generate(
      maxSurah,
      (index) {
        final int surah = index + 1;
        final ayahMap = bySurah[surah];
        if (ayahMap == null || ayahMap.isEmpty) {
          throw QuranTarteelException(
            QuranTarteelErrorCode.invalidReferenceData,
            'Missing surah $surah in contiguous 1..$maxSurah sequence',
          );
        }
        final int ayahCount = ayahMap.length;
        return List<QuranVerse>.generate(ayahCount, (aIdx) {
          final int ayah = aIdx + 1;
          final verse = ayahMap[ayah];
          if (verse == null) {
            throw QuranTarteelException(
              QuranTarteelErrorCode.invalidReferenceData,
              'Missing ayah "$surah:$ayah" in contiguous 1..$ayahCount sequence',
            );
          }
          return verse;
        }, growable: false);
      },
      growable: false,
    );

    return surahs;
  }

  static (int surah, int ayah) _parseVerseKey(String key) {
    final int colon = key.indexOf(':');
    if (colon <= 0 || colon >= key.length - 1 || key.indexOf(':', colon + 1) != -1) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'Invalid verse key "$key"; expected "surah:ayah"',
      );
    }
    final int? surah = int.tryParse(key.substring(0, colon));
    final int? ayah = int.tryParse(key.substring(colon + 1));
    if (surah == null || ayah == null || surah < 1 || ayah < 1) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'Invalid verse coordinate in key "$key"',
      );
    }
    return (surah, ayah);
  }

  static QuranVerse _parseVerse(
    int surah,
    int ayah,
    String key,
    List<dynamic> rawWords,
  ) {
    final List<String> phonemeWords = [];
    final List<List<WordTajweedRule>> wordRules = [];
    final List<List<int>> wordCharClasses = [];
    final List<List<String>> wordForms = [];

    for (int i = 0; i < rawWords.length; i++) {
      final rawWord = rawWords[i];
      if (rawWord is! Map) {
        throw QuranTarteelException(
          QuranTarteelErrorCode.invalidReferenceData,
          'Word $i in "$key" must be a JSON object',
        );
      }

      final Object? rawPhoneme = rawWord['p'];
      if (rawPhoneme is! String || rawPhoneme.isEmpty) {
        throw QuranTarteelException(
          QuranTarteelErrorCode.invalidReferenceData,
          'Word $i in "$key" must have non-empty String "p"',
        );
      }

      final List<WordTajweedRule> rules = _parseRules(rawWord['r'], key, i);
      final List<int> charClasses = _parseCharClasses(
        rawWord['c'],
        phonemeLen: rawPhoneme.length,
        ruleCount: rules.length,
        key: key,
        wordIdx: i,
      );
      final List<String> forms = _parseForms(rawWord['f'], key, i);

      phonemeWords.add(rawPhoneme);
      wordRules.add(rules);
      wordCharClasses.add(charClasses);
      wordForms.add(forms);
    }

    return QuranVerse(
      surah: surah,
      ayah: ayah,
      textPhoneme: phonemeWords.join(''),
      phonemeWords: List<String>.unmodifiable(phonemeWords),
      wordRules: List<List<WordTajweedRule>>.unmodifiable(wordRules),
      wordCharClasses: List<List<int>>.unmodifiable(wordCharClasses),
      wordForms: List<List<String>>.unmodifiable(wordForms),
    );
  }

  static List<WordTajweedRule> _parseRules(
    Object? rawRules,
    String key,
    int wordIdx,
  ) {
    if (rawRules == null) return const [];
    if (rawRules is! List) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        '"r" in "$key"[$wordIdx] must be a list',
      );
    }
    if (rawRules.isEmpty) return const [];

    return List<WordTajweedRule>.unmodifiable([
      for (int rIdx = 0; rIdx < rawRules.length; rIdx++)
        _parseRule(rawRules[rIdx], key, wordIdx, rIdx),
    ]);
  }

  static WordTajweedRule _parseRule(
    Object? rawRule,
    String key,
    int wordIdx,
    int rIdx,
  ) {
    if (rawRule is! Map) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'Rule $rIdx in "$key"[$wordIdx] must be an object',
      );
    }
    final Object? rawId = rawRule['id'];
    if (rawId is! int) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'Rule $rIdx in "$key"[$wordIdx] missing int "id"',
      );
    }
    final int? goldenLen = _goldenLenByRuleId[rawId];
    if (goldenLen == null) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'Unknown rule id $rawId in "$key"[$wordIdx]',
      );
    }

    final Object? rawQ = rawRule['q'];
    if (rawQ != null && (rawQ is! int || rawQ < 0 || rawQ > 2)) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'Invalid "q" value in "$key"[$wordIdx] rule $rIdx',
      );
    }
    final Object? rawG = rawRule['g'];
    if (rawG != null && (rawG is! int || rawG < 0 || rawG > 4)) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        'Invalid "g" value in "$key"[$wordIdx] rule $rIdx',
      );
    }

    final int q = (rawQ as int?) ?? 0;
    final int g = (rawG as int?) ?? 0;
    return WordTajweedRule(
      ruleId: rawId,
      goldenLen: goldenLen,
      hasQalqalah: rawId == 8 || q > 0,
      ghunnaExpected: g,
      qalqalahExpected: q,
    );
  }

  static List<int> _parseCharClasses(
    Object? rawClasses, {
    required int phonemeLen,
    required int ruleCount,
    required String key,
    required int wordIdx,
  }) {
    if (rawClasses == null) {
      if (ruleCount > 0) {
        throw QuranTarteelException(
          QuranTarteelErrorCode.invalidReferenceData,
          'Word $wordIdx in "$key" defines "r" without matching "c"',
        );
      }
      return List<int>.filled(phonemeLen, 0, growable: false);
    }

    if (rawClasses is! List || rawClasses.length != phonemeLen) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        '"c" in "$key"[$wordIdx] must be a list of length $phonemeLen',
      );
    }

    final List<int> classes = List<int>.filled(phonemeLen, 0, growable: false);
    for (int i = 0; i < phonemeLen; i++) {
      final Object? v = rawClasses[i];
      if (v is! int || v < 0 || v > ruleCount) {
        throw QuranTarteelException(
          QuranTarteelErrorCode.invalidReferenceData,
          'Invalid char class $v in "$key"[$wordIdx][$i] (ruleCount=$ruleCount)',
        );
      }
      classes[i] = v;
    }
    return classes;
  }

  static List<String> _parseForms(
    Object? rawForms,
    String key,
    int wordIdx,
  ) {
    if (rawForms == null) return const [];
    if (rawForms is! List) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
        '"f" in "$key"[$wordIdx] must be a list',
      );
    }
    if (rawForms.isEmpty) return const [];
    return List<String>.unmodifiable([
      for (final f in rawForms)
        if (f is String)
          f
        else
          throw QuranTarteelException(
            QuranTarteelErrorCode.invalidReferenceData,
            'Non-string alternate form in "$key"[$wordIdx]',
          ),
    ]);
  }
}
