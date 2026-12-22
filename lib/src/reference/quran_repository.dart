// lib/src/reference/quran_repository.dart
// Strict in-memory Surah/Ayah reference cache decoded directly from `words_phonemes.json`.

import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import '../core_types.dart';
import 'words_phonemes_loader.dart';

/// Immutable contiguous alignment track mapping flat 0-based word indices
/// (`0..wordCount - 1`) to canonical 1-based [QuranWordKey] addresses.
class QuranTrack {
  final String fullPhonemes;
  final List<int> wordBoundaries;
  final List<QuranWordKey> wordKeys;
  final List<List<WordTajweedRule>> wordRules;
  final List<int> charRuleClasses;
  final List<List<ComposedWord>> wordForms;

  int get wordCount => wordKeys.length;

  const QuranTrack({
    required this.fullPhonemes,
    required this.wordBoundaries,
    required this.wordKeys,
    required this.wordRules,
    required this.charRuleClasses,
    required this.wordForms,
  });
}

/// Strict in-memory cache of Surah/Ayah phonetic words and Tajweed rules decoded
/// directly from `words_phonemes.json`.
class QuranRepository {
  /// Package asset path of the bundled `words_phonemes.json` phonetic reference.
  static const String bundledAssetPath =
      'packages/quran_tarteel/assets/words_phonemes.json';

  List<List<QuranVerse>>? _surahs;

  QuranRepository();

  /// Loads the bundled `words_phonemes.json` asset shipped inside `quran_tarteel`
  /// and returns a ready-to-use [QuranRepository].
  static Future<QuranRepository> loadBundled({
    AssetBundle? bundle,
    String assetKey = bundledAssetPath,
  }) async {
    final repo = QuranRepository();
    await repo.loadAsset(bundle: bundle, assetKey: assetKey);
    return repo;
  }

  /// Loads `words_phonemes.json` from [assetKey] (defaults to [bundledAssetPath])
  /// into this repository instance.
  Future<void> loadAsset({
    AssetBundle? bundle,
    String assetKey = bundledAssetPath,
  }) async {
    final jsonString = await (bundle ?? rootBundle).loadString(assetKey);
    loadJsonString(jsonString);
  }

  /// Whether `words_phonemes.json` reference data has been loaded.
  bool get isLoaded => _surahs != null;

  List<List<QuranVerse>> get _loadedSurahs {
    final surahs = _surahs;
    if (surahs == null) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    return surahs;
  }

  /// Total number of Surahs present in the loaded dataset.
  int get surahCount => _loadedSurahs.length;

  /// Loads reference data directly from a `words_phonemes.json` JSON string.
  ///
  /// Throws [StateError] if already loaded unless [forceReload] is `true`.
  /// Throws [QuranTarteelException] (`invalidReferenceData`) if malformed.
  void loadJsonString(
    String jsonString, {
    bool forceReload = false,
  }) {
    if (_surahs != null && !forceReload) {
      throw StateError(
        'QuranRepository is already loaded. Pass forceReload: true to replace.',
      );
    }
    _surahs = WordsPhonemesLoader.parseJsonString(jsonString);
  }

  /// Returns all composed verses for 1-based [surah].
  List<QuranVerse> getSurah(int surah) {
    final surahs = _loadedSurahs;
    RangeError.checkValueInInterval(surah, 1, surahs.length, 'surah');
    return surahs[surah - 1];
  }

  /// Returns the 0-based word offset within 1-based [surah] for 1-based `(ayah, word)`.
  int wordOffsetInSurah(int surah, int ayah, [int word = 1]) {
    final verses = getSurah(surah);
    RangeError.checkValueInInterval(ayah, 1, verses.length, 'ayah');
    RangeError.checkValueInInterval(word, 1, verses[ayah - 1].wordCount, 'word');
    int offset = word - 1;
    for (int i = 0; i < ayah - 1; i++) {
      offset += verses[i].wordCount;
    }
    return offset;
  }

  /// Returns the composed [QuranVerse] for 1-based `(surah, ayah)`.
  QuranVerse getVerse(int surah, int ayah) {
    final verses = getSurah(surah);
    RangeError.checkValueInInterval(ayah, 1, verses.length, 'ayah');
    return verses[ayah - 1];
  }

  /// Builds an alignment [QuranTrack] covering all words in 1-based [surah].
  QuranTrack buildSurahTrack(int surah) {
    final last = getSurah(surah).last;
    return buildRangeTrack(
      (surah: surah, ayah: 1, word: 1),
      (surah: surah, ayah: last.ayah, word: last.wordCount),
    );
  }

  /// Builds an alignment [QuranTrack] across inclusive 1-based `[start, end]`.
  QuranTrack buildRangeTrack(QuranWordKey start, QuranWordKey end) {
    if (start.compareTo(end) > 0) {
      throw ArgumentError('Track start ($start) must be <= end ($end).');
    }
    final surahs = _loadedSurahs;
    RangeError.checkValueInInterval(start.surah, 1, surahs.length, 'start.surah');
    RangeError.checkValueInInterval(end.surah, 1, surahs.length, 'end.surah');

    final phonemeBuf = StringBuffer();
    final boundaries = [0];
    final keys = <QuranWordKey>[];
    final rules = <List<WordTajweedRule>>[];
    final charClasses = <int>[];
    final forms = <List<ComposedWord>>[];

    for (int s = start.surah; s <= end.surah; s++) {
      final verses = surahs[s - 1];
      final firstAyah = s == start.surah ? start.ayah : 1;
      final lastAyah = s == end.surah ? end.ayah : verses.length;
      RangeError.checkValueInInterval(firstAyah, 1, verses.length, 'start.ayah');
      RangeError.checkValueInInterval(lastAyah, 1, verses.length, 'end.ayah');

      for (int a = firstAyah; a <= lastAyah; a++) {
        final verse = verses[a - 1];
        final firstWord = (s == start.surah && a == start.ayah) ? start.word : 1;
        final lastWord = (s == end.surah && a == end.ayah) ? end.word : verse.wordCount;
        RangeError.checkValueInInterval(firstWord, 1, verse.wordCount, 'start.word');
        RangeError.checkValueInInterval(lastWord, 1, verse.wordCount, 'end.word');

        for (int w = firstWord; w <= lastWord; w++) {
          final i = w - 1;
          phonemeBuf.write(verse.phonemeWords[i]);
          boundaries.add(phonemeBuf.length);
          keys.add((surah: s, ayah: a, word: w));
          rules.add(verse.wordRules[i]);
          charClasses.addAll(verse.wordCharClasses[i]);
          forms.add(verse.wordForms[i]);
        }
      }
    }

    return QuranTrack(
      fullPhonemes: phonemeBuf.toString(),
      wordBoundaries: boundaries,
      wordKeys: keys,
      wordRules: rules,
      charRuleClasses: charClasses,
      wordForms: forms,
    );
  }
}
