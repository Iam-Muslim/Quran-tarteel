// lib/src/core_types.dart
// Typed domain codes, compact 32-bit coordinates, phonetic predicates, and acoustic frames.

import 'dart:typed_data';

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
    final plain = '[$ts][${level.name.toUpperCase()}][$tag] $message';
    if (!ansi) return plain;
    final code = switch (level) {
      QuranTarteelLogLevel.error => '31',
      QuranTarteelLogLevel.warning =>
        message.startsWith('Skipped') ? '31' : '33',
      QuranTarteelLogLevel.info =>
        message.startsWith('Auto-reanchored') ? '32' : '36',
      QuranTarteelLogLevel.debug =>
        message.startsWith('Matched') ? '32' : '90',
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

/// Compact 32-bit packing for `(surah, ayah, word0)` and `(surah, ayah)` keys.
abstract final class QuranCoordinate {
  static int packWordKey(int surah, int ayah, int word0) =>
      ((surah & 0xFF) << 20) | ((ayah & 0xFFF) << 8) | (word0 & 0xFF);

  static (int surah, int ayah, int word0) unpackWordKey(int key) => (
        (key >> 20) & 0xFF,
        (key >> 8) & 0xFFF,
        key & 0xFF,
      );

  static int packAyahKey(int surah, int ayah) =>
      ((surah & 0xFFFF) << 16) | (ayah & 0xFFFF);

  static (int surah, int ayah) unpackAyahKey(int key) => (
        (key >> 16) & 0xFFFF,
        key & 0xFFFF,
      );
}

/// Stateless tj3 phonetic character predicates and UTF-16 code-unit constants.
abstract final class PhoneticSymbols {
  static const int wordBarCodeUnit = 0x007C; // '|'
  static const int vowelACodeUnit = 0x61; // 'a'
  static const int vowelICodeUnit = 0x69; // 'i'
  static const int vowelUCodeUnit = 0x75; // 'u'
  static const int nunCodeUnit = 0x0646; // 'ن'
  static const int nasalNunCodeUnit = 0x06BA; // 'ں'
  static const int meemCodeUnit = 0x0645; // 'م'

  static bool isControlToken(String token) =>
      token.isEmpty ||
      token.startsWith('<') ||
      token == '|';

  static bool isVowelChar(int code) =>
      code == vowelACodeUnit || code == vowelICodeUnit || code == vowelUCodeUnit;

  static bool isTanweenNasalChar(int code) =>
      code == nunCodeUnit || code == nasalNunCodeUnit || code == meemCodeUnit;

  static bool isMaddLongVowel(String text, int idx) {
    if (idx < 0 || idx >= text.length) return false;
    final int code = text.codeUnitAt(idx);
    if (!isVowelChar(code)) return false;
    if (idx > 0 && text.codeUnitAt(idx - 1) == code) return true;
    if (idx + 1 < text.length && text.codeUnitAt(idx + 1) == code) return true;
    return false;
  }

  static bool isTashkeelChar(String text, int idx) {
    if (idx < 0 || idx >= text.length) return false;
    return isVowelChar(text.codeUnitAt(idx)) && !isMaddLongVowel(text, idx);
  }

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

/// Frame-averaged neural metrics for one recognized token from TajweedFormer V4
/// active heads (`log_probs`, `attr_qalqalah`, `conf`).
class TokenNeuralAcoustics {
  final double qalqalahScore;
  final double? confScore;
  final double? topLogProb;
  final Map<String, double> altProbs;

  const TokenNeuralAcoustics({
    this.qalqalahScore = 0.0,
    this.confScore,
    this.topLogProb,
    this.altProbs = const {},
  });

  double probOf(String token) => altProbs[token] ?? 0.0;
}

/// Sliding acoustic head slice carried alongside [TranscriptionResult] for
/// calibrated fused-CTC LLR verification (`log_probs` + `inter1_log_probs`).
class AcousticHeadWindow {
  final int frameMs;
  final int firstFrame;
  final int frameCount;
  final int vocabCount;
  final int blankId;
  final int? wordBarId;
  final List<String> vocabNames;
  final Float32List logProbs;
  final Float32List? inter1LogProbs;

  const AcousticHeadWindow({
    required this.frameMs,
    required this.firstFrame,
    required this.frameCount,
    required this.vocabCount,
    required this.blankId,
    required this.wordBarId,
    required this.vocabNames,
    required this.logProbs,
    this.inter1LogProbs,
  });

  /// Returns a sliced window beginning at global base frame [startGlobalFrame].
  AcousticHeadWindow sliceFromGlobalFrame(int startGlobalFrame) {
    if (startGlobalFrame <= firstFrame || frameCount == 0 || vocabCount <= 0) {
      return this;
    }
    final int skip = startGlobalFrame - firstFrame;
    if (skip >= frameCount) {
      return AcousticHeadWindow(
        frameMs: frameMs,
        firstFrame: firstFrame + frameCount,
        frameCount: 0,
        vocabCount: vocabCount,
        blankId: blankId,
        wordBarId: wordBarId,
        vocabNames: vocabNames,
        logProbs: Float32List(0),
      );
    }

    final int elemStart = skip * vocabCount;
    final int keepFrames = frameCount - skip;
    final Float32List subLog =
        Float32List.sublistView(logProbs, elemStart, frameCount * vocabCount);
    final Float32List? subInter1 =
        (inter1LogProbs != null &&
                inter1LogProbs!.length >= frameCount * vocabCount)
            ? Float32List.sublistView(
                inter1LogProbs!,
                elemStart,
                frameCount * vocabCount,
              )
            : null;

    return AcousticHeadWindow(
      frameMs: frameMs,
      firstFrame: startGlobalFrame,
      frameCount: keepFrames,
      vocabCount: vocabCount,
      blankId: blankId,
      wordBarId: wordBarId,
      vocabNames: vocabNames,
      logProbs: subLog,
      inter1LogProbs: subInter1,
    );
  }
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
  final AcousticHeadWindow? headWindow;
  final int streamEpoch;
  final double? audioElapsedSeconds;

  const TranscriptionResult({
    required this.text,
    this.isFinal = false,
    this.startTime = 0,
    this.tokens = const [],
    this.timestamps = const [],
    this.durations = const [],
    this.neuralAcoustics = const [],
    this.headWindow,
    this.streamEpoch = 0,
    this.audioElapsedSeconds,
  });
}
