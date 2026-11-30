import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';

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

    test('matches exact ayah and respects caller-supplied ignorePrefixes', () async {
      final repo = QuranRepository.fromJsonString(_searchJson);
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
      final repo = QuranRepository.fromJsonString(_searchJson);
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
      final repo = QuranRepository.fromJsonString(_searchJson);
      final controller = VoiceSearchController(repository: repo);
      final logs = <QuranTarteelLog>[];
      final sub = controller.onLog.listen(logs.add);

      await controller.preloadIndex();
      await controller.stopSearch('لaهuحaد');
      expect(logs, isEmpty);

      controller.enableDebugLogs = true;
      await controller.stopSearch('لaهuحaد');
      expect(logs, isNotEmpty);
      expect(logs.single.tag, 'VoiceSearch');
      expect(logs.single.message, contains('Matched'));

      await sub.cancel();
      controller.dispose();
    });
  });
}
