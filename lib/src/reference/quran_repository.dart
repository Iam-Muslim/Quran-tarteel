// lib/src/reference/quran_repository.dart
// Strict in-memory Surah/Ayah reference cache decoded directly from `words_phonemes.json`.

import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import '../core_types.dart';
import 'words_phonemes_loader.dart';

/// Strict in-memory cache of Surah/Ayah phonetic words and Tajweed rules decoded
/// directly from `words_phonemes.json`.
class QuranRepository {
  /// Package asset path of the bundled `words_phonemes.json` phonetic reference.
  static const String bundledAssetPath =
      'packages/quran_tarteel/assets/words_phonemes.json';

  List<List<QuranVerse>>? _surahs;

  final Map<int, List<ContinuousQuranWord>> _surahWordsCache = {};
  final Map<int, Map<int, int>> _ayahStartWordIndexCache = {};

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

  /// Constructs a repository and immediately loads [jsonString].
  factory QuranRepository.fromJsonString(String jsonString) {
    final repo = QuranRepository();
    repo.loadJsonString(jsonString);
    return repo;
  }

  /// Constructs a repository and immediately loads an already-decoded [jsonMap].
  factory QuranRepository.fromJsonMap(Map<dynamic, dynamic> jsonMap) {
    final repo = QuranRepository();
    repo.loadJsonMap(jsonMap);
    return repo;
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
    final parsed = WordsPhonemesLoader.parseJsonString(jsonString);
    _setLoadedSurahs(parsed);
  }

  /// Loads reference data directly from an already-decoded `"$surah:$ayah"` map.
  ///
  /// Throws [StateError] if already loaded unless [forceReload] is `true`.
  /// Throws [QuranTarteelException] (`invalidReferenceData`) if malformed.
  void loadJsonMap(
    Map<dynamic, dynamic> jsonMap, {
    bool forceReload = false,
  }) {
    if (_surahs != null && !forceReload) {
      throw StateError(
        'QuranRepository is already loaded. Pass forceReload: true to replace.',
      );
    }
    final parsed = WordsPhonemesLoader.parseJsonMap(jsonMap);
    _setLoadedSurahs(parsed);
  }

  void _setLoadedSurahs(List<List<QuranVerse>> parsed) {
    _surahWordsCache.clear();
    _ayahStartWordIndexCache.clear();
    _surahs = parsed;
  }

  /// Returns all composed verses for 1-based [surah].
  List<QuranVerse> getSurah(int surah) {
    final surahs = _loadedSurahs;
    RangeError.checkValueInInterval(surah, 1, surahs.length, 'surah');
    return surahs[surah - 1];
  }

  /// Returns the flattened continuous word sequence across 1-based [surah].
  List<ContinuousQuranWord> getSurahWords(int surah) {
    final verses = getSurah(surah);
    final cached = _surahWordsCache[surah];
    if (cached != null) return cached;

    final List<ContinuousQuranWord> words = [];
    final Map<int, int> ayahStartMap = {};
    int globalIdx = 0;

    for (final verse in verses) {
      ayahStartMap[verse.ayah] = globalIdx;
      for (int i = 0; i < verse.phonemeWords.length; i++) {
        words.add(
          ContinuousQuranWord(
            globalIndex: globalIdx++,
            surah: verse.surah,
            ayah: verse.ayah,
            wordInAyah: i,
            phoneme: verse.phonemeWords[i],
            rules: verse.wordRules[i],
            charRuleClasses: verse.wordCharClasses[i],
            alternateForms: verse.wordForms[i],
          ),
        );
      }
    }

    _ayahStartWordIndexCache[surah] = ayahStartMap;
    _surahWordsCache[surah] = words;
    return words;
  }

  /// Returns the 0-based global word offset within [surah] where 1-based [ayah] starts.
  int getAyahStartGlobalIndex(int surah, int ayah) {
    getSurahWords(surah);
    final int? idx = _ayahStartWordIndexCache[surah]?[ayah];
    if (idx == null) {
      throw RangeError.value(ayah, 'ayah');
    }
    return idx;
  }

  /// Returns the 0-based global word offset within [surah] for `(ayah, wordIndex)`.
  int getWordGlobalIndex(int surah, int ayah, int wordIndex) {
    final verse = getVerse(surah, ayah);
    RangeError.checkValueInInterval(
      wordIndex,
      0,
      verse.wordCount - 1,
      'wordIndex',
    );
    return getAyahStartGlobalIndex(surah, ayah) + wordIndex;
  }

  /// Returns the composed [QuranVerse] for 1-based `(surah, ayah)`.
  QuranVerse getVerse(int surah, int ayah) {
    final verses = getSurah(surah);
    RangeError.checkValueInInterval(ayah, 1, verses.length, 'ayah');
    return verses[ayah - 1];
  }

  /// Returns the number of Uthmani words in 1-based `(surah, ayah)`.
  int getAyahWordCount(int surah, int ayah) =>
      getVerse(surah, ayah).wordCount;
}
