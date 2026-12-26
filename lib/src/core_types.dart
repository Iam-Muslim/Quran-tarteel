// lib/src/core_types.dart
// Typed domain codes, phonetic predicates, and acoustic frames.

enum WordEvaluationVerdict {
  correct,
  tajweedWarning,
  skipped,
}

enum SkipReason {
  skipped,
  mismatch,
}

enum QuranTarteelLogLevel {
  debug,
  info,
  warning,
  error,
}

/// Structured diagnostic log entry emitted when debug logging is enabled.
///
/// Listen via `QuranScorer.onLog` or `VoiceSearchController.onLog` and forward
/// to `debugPrint`, `dart:developer`, or an in-app diagnostics buffer.
class QuranTarteelLog {
  final QuranTarteelLogLevel level;
  final String tag;
  final String message;
  final DateTime timestamp;

  QuranTarteelLog(
    this.level,
    this.tag,
    this.message, {
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  static String _two(int n) => n.toString().padLeft(2, '0');
  static String _three(int n) => n.toString().padLeft(3, '0');

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is QuranTarteelLog &&
          runtimeType == other.runtimeType &&
          level == other.level &&
          tag == other.tag &&
          message == other.message &&
          timestamp == other.timestamp;

  @override
  int get hashCode => Object.hash(level, tag, message, timestamp);

  @override
  String toString({bool ansi = true}) {
    final t = timestamp;
    final ts =
        '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}.${_three(t.millisecond)}';
    final plain = '[$ts][$tag] $message';
    if (!ansi) return plain;
    final code = switch (level) {
      QuranTarteelLogLevel.error => '31',
      QuranTarteelLogLevel.warning =>
        message.startsWith('✗') ? '31' : '33',
      QuranTarteelLogLevel.info =>
        message.startsWith('↻') ? '32' : '36',
      QuranTarteelLogLevel.debug => message.startsWith('✓')
          ? '32'
          : message.startsWith('⚠')
              ? '33'
              : '90',
    };
    return '\x1B[${code}m$plain\x1B[0m';
  }
}

enum QuranTarteelErrorCode {
  uninitialized,
  disposed,
  invalidReferenceData,
  missingCalibrationThreshold,
  missingAcousticHead,
  isolateStartTimeout,
}

class QuranTarteelException implements Exception {
  final QuranTarteelErrorCode code;
  final Object? cause;

  const QuranTarteelException(this.code, [this.cause]);

  @override
  bool operator ==(Object other) =>
      other is QuranTarteelException &&
      other.code == code &&
      other.cause == cause;

  @override
  int get hashCode => Object.hash(code, cause);

  @override
  String toString() => cause == null
      ? 'QuranTarteelException(${code.name})'
      : 'QuranTarteelException(${code.name}: $cause)';
}

/// Stateless tj3 phonetic character predicates and UTF-16 code-unit constants.
abstract final class PhoneticSymbols {
  static const int vowelACodeUnit = 0x61; // 'a'
  static const int vowelICodeUnit = 0x69; // 'i'
  static const int vowelUCodeUnit = 0x75; // 'u'

  static bool isControlToken(String token) =>
      token.isEmpty ||
      token.startsWith('<') ||
      token == '|';

  static bool isVowelChar(int code) =>
      code == vowelACodeUnit || code == vowelICodeUnit || code == vowelUCodeUnit;

  /// Counts non-vowel consonant symbols in `text[start..end)`.
  static int countConsonants(String text, [int start = 0, int? end]) {
    final int limit = end == null || end > text.length ? text.length : end;
    int count = 0;
    for (int i = start < 0 ? 0 : start; i < limit; i++) {
      if (!isVowelChar(text.codeUnitAt(i))) count++;
    }
    return count;
  }

  /// Whether `text[start..end)` contains at least one consonant symbol.
  static bool hasConsonant(String text, [int start = 0, int? end]) {
    final int limit = end == null || end > text.length ? text.length : end;
    for (int i = start < 0 ? 0 : start; i < limit; i++) {
      if (!isVowelChar(text.codeUnitAt(i))) return true;
    }
    return false;
  }
}

/// Frame-averaged neural metrics for one recognized token from TajweedFormer
/// active heads (`log_probs`, `attr_qalqalah`, `conf`).
class TokenNeuralAcoustics {
  /// Calibrated Qalqalah burst probability when the post-release window is
  /// fully covered without gaps; `null` when unavailable/incomplete.
  final double? qalqalahScore;
  final bool isQalqalahComplete;
  final bool hasQalqalahGap;
  final Map<String, double> altProbs;

  /// Letters the model heard just before this token, but did not write (often the
  /// first letters after a pause), with their probability.
  final Map<String, double> faintBefore;

  /// Whole words the model heard just before this token, but did not write: at
  /// least three weak letters close after each other. Their times (s) count from
  /// the end of this token, so they are negative.
  final List<({String token, double start, double end})> whisperedBefore;

  /// Whether this letter comes from [whisperedBefore].
  final bool isWhispered;

  const TokenNeuralAcoustics({
    this.qalqalahScore,
    this.isQalqalahComplete = false,
    this.hasQalqalahGap = false,
    this.altProbs = const {},
    this.faintBefore = const {},
    this.whisperedBefore = const [],
    this.isWhispered = false,
  });

  double probOf(String token) => altProbs[token] ?? 0.0;
}

/// Unified decoded acoustic payload consumed by [QuranScorer] or standalone ASR consumers.
class TranscriptionResult {
  final String text;
  final bool isFinal;
  final int startTime;
  final List<String> tokens;
  final List<double> timestamps;
  final List<double> durations;
  final List<TokenNeuralAcoustics> neuralAcoustics;
  final int streamEpoch;
  final bool speech;

  const TranscriptionResult({
    required this.text,
    this.isFinal = false,
    this.startTime = 0,
    this.tokens = const [],
    this.timestamps = const [],
    this.durations = const [],
    this.neuralAcoustics = const [],
    this.streamEpoch = 0,
    this.speech = false,
  });
}

/// Canonical 1-based Quran word address (`surah:ayah:word`).
typedef QuranWordKey = ({int surah, int ayah, int word});

/// Half-open phoneme span `[start, end)` relative to a matched word form
/// (`variantIndex == -1` canonical, `>= 0` `alternateForms[variantIndex]`).
typedef PhonemeSpan = ({int variantIndex, int start, int end});

extension QuranWordKeyX on QuranWordKey {
  String toLocation() => '$surah:$ayah:$word';

  int compareTo(QuranWordKey other) {
    final s = surah.compareTo(other.surah);
    if (s != 0) return s;
    final a = ayah.compareTo(other.ayah);
    return a != 0 ? a : word.compareTo(other.word);
  }
}
