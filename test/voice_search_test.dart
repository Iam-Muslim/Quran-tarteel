import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/search/fuzzy_matcher.dart';

const String _searchJson = '''
{
  "1:1": [
    {"p": "بiسmلaه"}
  ],
  "1:2": [
    {"p": "لaهuحaد"}
  ]
}
''';

void main() {
  group('VoiceSearchController', () {
    test('throws uninitialized when repository is not loaded', () async {
      final controller = VoiceSearchController(repository: QuranRepository());
      await expectLater(
        controller.preloadIndex(),
        throwsA(isA<QuranTarteelException>()),
      );
      controller.dispose();
    });

    test('a controller disposed while loading stays closed', () async {
      final controller = VoiceSearchController(
        repository: QuranRepository()..loadJsonString(_searchJson),
      );
      final loading = controller.preloadIndex();
      controller.dispose();
      await loading;
      expect(controller.isLoaded, isFalse);
    });

    test('matches exact ayah and strips caller-supplied ignorePrefixes', () async {
      final repo = QuranRepository()..loadJsonString(_searchJson);
      final controller = VoiceSearchController(
        repository: repo,
        ignorePrefixes: const ['بiسmلaه'],
      );
      await controller.preloadIndex();

      final res = await controller.stopSearch('لaهuحaد');
      expect(res, isNotNull);
      expect(res!.topMatch?.surah, 1);
      expect(res.topMatch?.ayah, 2);
      expect(res.isUnique, isTrue);

      controller.dispose();
    });

    test('honors caller errorRatio directly when opt-in heuristics are off', () async {
      final repo = QuranRepository()..loadJsonString(_searchJson);
      final strictController = VoiceSearchController(repository: repo);
      await strictController.preloadIndex();

      // Ayah 2 is 'لaهuحaد' (7 chars); 'لaهiحiد' has 2 substitutions.
      // With strict errorRatio: 0.0 it must NOT match; with errorRatio: 0.35 (maxEdits=2) it matches.
      final miss = await strictController.stopSearch('لaهiحiد', errorRatio: 0.0);
      expect(miss, isNull);

      final hit = await strictController.stopSearch('لaهiحiد', errorRatio: 0.35);
      expect(hit, isNotNull);
      expect(hit!.topMatch?.ayah, 2);

      strictController.dispose();
    });

    test('emits onLog entries only when enableDebugLogs is true', () async {
      final repo = QuranRepository()..loadJsonString(_searchJson);
      final controller = VoiceSearchController(repository: repo);
      final logs = <QuranTarteelLog>[];
      final sub = controller.onLog.listen(logs.add);

      await controller.preloadIndex();
      await controller.stopSearch('لaهuحaد');
      expect(logs, isEmpty);

      controller.enableDebugLogs = true;
      await controller.stopSearch('لaهuحaد');
      await Future<void>.delayed(Duration.zero);
      expect(logs, isNotEmpty);
      expect(logs.single.tag, 'VoiceSearch');
      expect(logs.single.message, contains('Matched'));

      await sub.cancel();
      controller.dispose();
    });

    test('ayahFilter scopes candidates and disambiguates cross-surah repeats',
        () async {
      const multiJson = '''
{
  "1:1": [
    {"p": "اlم"}
  ],
  "1:2": [
    {"p": "ذaلiكa"},
    {"p": "كiتaبu"}
  ],
  "2:1": [
    {"p": "اlم"}
  ],
  "2:2": [
    {"p": "ذaلiكa"},
    {"p": "كiتaبu"}
  ]
}
''';
      final repo = QuranRepository()..loadJsonString(multiJson);
      final controller = VoiceSearchController(repository: repo);
      await controller.preloadIndex();

      // Unscoped search sees both 1:2 and 2:2 with dist=0 -> not unique.
      final globalHit = await controller.processRealtime('ذaلiكaكiتaبu');
      expect(globalHit, isNull); // processRealtime returns non-null only if isUnique
      expect(controller.currentResult?.candidates.length, 2);
      expect(controller.currentResult?.isUnique, isFalse);

      // Scoped to Surah 1 (e.g. active Mushaf page): unique match!
      final scopedHit = await controller.processRealtime(
        'ذaلiكaكiتaبu',
        ayahFilter: (surah, ayah) => surah == 1,
      );
      expect(scopedHit, isNotNull);
      expect(scopedHit!.isUnique, isTrue);
      expect(scopedHit.topMatch?.surah, 1);
      expect(scopedHit.topMatch?.ayah, 2);

      // Default minLength (6 for processRealtime, 4 for stopSearch) ignores 3-char 'اlم';
      // overriding minLength allows matching short verses cleanly without touching defaults.
      expect(
        await controller.processRealtime(
          'اlم',
          ayahFilter: (surah, ayah) => surah == 1,
        ),
        isNull,
      );
      final shortRealtimeHit = await controller.processRealtime(
        'اlم',
        minLength: 2,
        errorRatio: 0.0,
        ayahFilter: (surah, ayah) => surah == 1,
      );
      expect(shortRealtimeHit, isNotNull);
      expect(shortRealtimeHit!.topMatch?.surah, 1);
      expect(shortRealtimeHit.topMatch?.ayah, 1);

      expect(
        await controller.stopSearch(
          'اlم',
          ayahFilter: (surah, ayah) => surah == 1,
        ),
        isNull,
      );
      final shortStopHit = await controller.stopSearch(
        'اlم',
        minLength: 2,
        errorRatio: 0.0,
        ayahFilter: (surah, ayah) => surah == 1,
      );
      expect(shortStopHit, isNotNull);
      expect(shortStopHit!.topMatch?.surah, 1);
      expect(shortStopHit.topMatch?.ayah, 1);

      // Clamping minLength <= 0 to >= 1 prevents empty queries.
      expect(await controller.stopSearch('', minLength: 0), isNull);

      controller.dispose();
    });

    test('strips ignorePrefixes and rescues noisy starts with allowSuffixFallback',
        () async {
      const longJson = '''
{
  "1:1": [{"p": "بiسmلaهiرaحmنiرaحiiم"}],
  "1:2": [{"p": "ءaلحaمدuلiلaaهiرaبiلaعaaلaمiiن"}]
}
''';
      final repo = QuranRepository()..loadJsonString(longJson);
      const isti = 'ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم';
      const ayah2 = 'ءaلحaمدuلiلaaهiرaبiلaعaaلaمiiن';

      final plain = VoiceSearchController(repository: repo);
      await plain.preloadIndex();
      expect(await plain.stopSearch('$isti$ayah2'), isNull);
      plain.dispose();

      final withPrefix = VoiceSearchController(
        repository: repo,
        ignorePrefixes: const [isti],
      );
      await withPrefix.preloadIndex();
      final prefixHit = await withPrefix.stopSearch('$isti$ayah2');
      expect(prefixHit?.topMatch?.surah, 1);
      expect(prefixHit?.topMatch?.ayah, 2);
      expect(prefixHit?.topMatch?.distance, 0);
      withPrefix.dispose();

      final withSuffix = VoiceSearchController(
        repository: repo,
        allowSuffixFallback: true,
      );
      await withSuffix.preloadIndex();
      final suffixHit = await withSuffix.stopSearch('تaخaضaصu$ayah2');
      expect(suffixHit?.topMatch?.surah, 1);
      expect(suffixHit?.topMatch?.ayah, 2);
      withSuffix.dispose();
    });
  });

  group('findNearMatches', () {
    test('handles exact, fuzzy, empty, and >64-char queries safely', () {
      expect(findNearMatches('', 'abc', 1), isEmpty);
      expect(findNearMatches('abc', '', 1), isEmpty);
      expect(findNearMatches('abc', 'abc', -1), isEmpty);

      final exact = findNearMatches('لaهuحaد', 'xxلaهuحaدyy', 0);
      expect(exact.length, 1);
      expect(exact.single.start, 2);
      expect(exact.single.end, 9);
      expect(exact.single.dist, 0);

      final sub = findNearMatches('لaهuحaد', 'xxلaهiحaدyy', 1);
      expect(sub.length, 1);
      expect(sub.single.dist, 1);

      final longQuery = List.filled(65, 'ا').join();
      final longHits = findNearMatches(longQuery, 'بب$longQueryتت', 1);
      expect(longHits.length, 1);
      expect(longHits.single.dist, 0);
    });
  });
}
