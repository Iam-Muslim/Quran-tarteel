// lib/src/config.dart
// Pure-Dart configuration models for DTW alignment, auto-reanchor, and Tajweed verification.

import 'calibration.dart';
import 'core_types.dart';

enum RecitationSpeed {
  fast,
  normal,
  slow;

  int get aaredMaddHarakat => switch (this) {
        RecitationSpeed.fast => 2,
        RecitationSpeed.normal => 4,
        RecitationSpeed.slow => 6,
      };

  int get leenMaddHarakat => switch (this) {
        RecitationSpeed.fast => 2,
        RecitationSpeed.normal => 4,
        RecitationSpeed.slow => 6,
      };

  int get monfaselMaddHarakat => switch (this) {
        RecitationSpeed.fast => 2,
        RecitationSpeed.normal => 4,
        RecitationSpeed.slow => 5,
      };

  int get mottaselMaddHarakat => switch (this) {
        RecitationSpeed.fast => 4,
        RecitationSpeed.normal => 4,
        RecitationSpeed.slow => 5,
      };

  int get mottaselMaddPauseHarakat => switch (this) {
        RecitationSpeed.fast => 4,
        RecitationSpeed.normal => 4,
        RecitationSpeed.slow => 6,
      };

  double get harakahBaseSeconds => switch (this) {
        RecitationSpeed.fast => 0.12,
        RecitationSpeed.normal => 0.15,
        RecitationSpeed.slow => 0.18,
      };
}

class TajweedConfig {
  final bool checkMadd;
  final bool checkTashkeel;
  final bool checkGhunnah;
  final bool checkShaddah;
  final bool checkQalqalah;
  final bool checkLetterSwap;
  final bool checkPlainLetters;
  final double? qalqalahTau;

  const TajweedConfig({
    this.checkMadd = true,
    this.checkTashkeel = true,
    this.checkGhunnah = true,
    this.checkShaddah = true,
    this.checkQalqalah = true,
    this.checkLetterSwap = true,
    this.checkPlainLetters = true,
    this.qalqalahTau,
  });

  const TajweedConfig.none({this.qalqalahTau})
      : checkMadd = false,
        checkTashkeel = false,
        checkGhunnah = false,
        checkShaddah = false,
        checkQalqalah = false,
        checkLetterSwap = false,
        checkPlainLetters = false;

  bool get isAnyCheckEnabled =>
      checkMadd ||
      checkTashkeel ||
      checkGhunnah ||
      checkShaddah ||
      checkQalqalah ||
      checkLetterSwap ||
      checkPlainLetters;

  TajweedConfig copyWith({
    bool? checkMadd,
    bool? checkTashkeel,
    bool? checkGhunnah,
    bool? checkShaddah,
    bool? checkQalqalah,
    bool? checkLetterSwap,
    bool? checkPlainLetters,
    double? qalqalahTau,
  }) {
    return TajweedConfig(
      checkMadd: checkMadd ?? this.checkMadd,
      checkTashkeel: checkTashkeel ?? this.checkTashkeel,
      checkGhunnah: checkGhunnah ?? this.checkGhunnah,
      checkShaddah: checkShaddah ?? this.checkShaddah,
      checkQalqalah: checkQalqalah ?? this.checkQalqalah,
      checkLetterSwap: checkLetterSwap ?? this.checkLetterSwap,
      checkPlainLetters: checkPlainLetters ?? this.checkPlainLetters,
      qalqalahTau: qalqalahTau ?? this.qalqalahTau,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TajweedConfig &&
          runtimeType == other.runtimeType &&
          checkMadd == other.checkMadd &&
          checkTashkeel == other.checkTashkeel &&
          checkGhunnah == other.checkGhunnah &&
          checkShaddah == other.checkShaddah &&
          checkQalqalah == other.checkQalqalah &&
          checkLetterSwap == other.checkLetterSwap &&
          checkPlainLetters == other.checkPlainLetters &&
          qalqalahTau == other.qalqalahTau;

  @override
  int get hashCode => Object.hash(
        checkMadd,
        checkTashkeel,
        checkGhunnah,
        checkShaddah,
        checkQalqalah,
        checkLetterSwap,
        checkPlainLetters,
        qalqalahTau,
      );
}

/// Author-calibrated matching presets from `calibration.json -> word.presets`.
///
/// Choose the preset that fits your reciter and grading goal:
/// - [beginner] (easy): Best for **very fast recitation** and **weaker or
///   non-native accents**. Widest Stage-1 edit tolerance and Stage-2 CTC
///   rejection disabled for zero acoustic false reds.
/// - [general] (normal — default): Best for **normal, everyday recitation**.
///   Balanced Stage-1 tolerance with Stage-2 CTC verification against
///   `word.presets.strict.tau`.
/// - [strict]: Best for **professional or slow recitation**, or when **grading
///   each word strictly**. Exact consonants required (`maxConsonantEdits: 0`),
///   tight vowel tolerance, and Stage-2 Bayes-tie (`0.0` nat) verification.
///
/// Note: Keep [MatchingStrictness] separate from [RecitationSpeed] (`slow`,
/// `normal`, `fast`), which controls Tajweed harakat duration thresholds.
enum MatchingStrictness {
  /// `strict`: for professional or slow recitation, or strict word-by-word grading.
  /// Requires exact consonants with minimal vowel tolerance and Stage-2 Bayes-tie verification.
  strict,

  /// `general`: default balanced preset for normal, everyday recitation.
  general,

  /// `beginner`: easy/forgiving preset for very fast recitation and weaker or non-native accents.
  beginner,
}

class MatchingPolicy {
  final int maxConsonantEdits;
  final int maxVowelEdits;
  final int maxSkipWords;
  final double vowelEditCost;
  final double vowelSubCost;
  final double longToShortCost;
  final double consonantEditCost;
  final double maxTotalCost;
  final bool allowTrailingConsonantDeletion;
  final bool capConsonantEditsByWordLength;

  const MatchingPolicy({
    this.maxConsonantEdits = 3,
    this.maxVowelEdits = 10,
    this.maxSkipWords = 3,
    this.vowelEditCost = 1.35,
    this.vowelSubCost = 2.05,
    this.longToShortCost = 0.70,
    this.consonantEditCost = 2.25,
    this.maxTotalCost = 6.5,
    this.allowTrailingConsonantDeletion = true,
    this.capConsonantEditsByWordLength = true,
  });

  double get resolvedPrefixSkipPenalty => consonantEditCost * 0.5;

  bool get isExactMatch => maxConsonantEdits == 0 && maxVowelEdits == 0;

  /// Builds Stage-1 DP candidate policy aligned to the three presets:
  /// - `strict`: professional/slow recitation or strict word grading (exact
  ///   consonants + tight vowel cap + Stage-2 Bayes tie `0.0` nats).
  /// - `general`: normal everyday recitation (balanced edits + Stage-2
  ///   `word.presets.strict.tau`).
  /// - `beginner`: very fast recitation or weaker accents (widest Stage-1 caps,
  ///   Stage-2 rejection disabled).
  factory MatchingPolicy.fromCalibration(
    CalibrationProfile profile, {
    MatchingStrictness strictness = MatchingStrictness.general,
  }) {
    final double? wordTau = profile.wordTauForStrictness(strictness);
    if (wordTau == null || wordTau <= 0) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.missingCalibrationThreshold,
        'Missing positive word.presets.${strictness.name}.tau in CalibrationProfile',
      );
    }

    const double l2s = 0.70;
    const double vEdit = 1.35;
    const double vSub = 2.05;
    const double cEdit = 2.25;

    return switch (strictness) {
      MatchingStrictness.strict => const MatchingPolicy(
          maxConsonantEdits: 0,
          maxVowelEdits: 2,
          maxSkipWords: 3,
          vowelEditCost: vEdit,
          vowelSubCost: vSub,
          longToShortCost: l2s,
          consonantEditCost: cEdit,
          maxTotalCost: 2.5,
          allowTrailingConsonantDeletion: false,
          capConsonantEditsByWordLength: true,
        ),
      MatchingStrictness.general => const MatchingPolicy(
          maxConsonantEdits: 3,
          maxVowelEdits: 10,
          maxSkipWords: 3,
          vowelEditCost: vEdit,
          vowelSubCost: vSub,
          longToShortCost: l2s,
          consonantEditCost: cEdit,
          maxTotalCost: 6.5,
          allowTrailingConsonantDeletion: true,
          capConsonantEditsByWordLength: true,
        ),
      MatchingStrictness.beginner => const MatchingPolicy(
          maxConsonantEdits: 4,
          maxVowelEdits: 14,
          maxSkipWords: 3,
          vowelEditCost: vEdit,
          vowelSubCost: vSub,
          longToShortCost: l2s,
          consonantEditCost: cEdit,
          maxTotalCost: 9.0,
          allowTrailingConsonantDeletion: true,
          capConsonantEditsByWordLength: false,
        ),
    };
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MatchingPolicy &&
          runtimeType == other.runtimeType &&
          maxConsonantEdits == other.maxConsonantEdits &&
          maxVowelEdits == other.maxVowelEdits &&
          maxSkipWords == other.maxSkipWords &&
          vowelEditCost == other.vowelEditCost &&
          vowelSubCost == other.vowelSubCost &&
          longToShortCost == other.longToShortCost &&
          consonantEditCost == other.consonantEditCost &&
          maxTotalCost == other.maxTotalCost &&
          allowTrailingConsonantDeletion ==
              other.allowTrailingConsonantDeletion &&
          capConsonantEditsByWordLength == other.capConsonantEditsByWordLength;

  @override
  int get hashCode => Object.hash(
        maxConsonantEdits,
        maxVowelEdits,
        maxSkipWords,
        vowelEditCost,
        vowelSubCost,
        longToShortCost,
        consonantEditCost,
        maxTotalCost,
        allowTrailingConsonantDeletion,
        capConsonantEditsByWordLength,
      );
}

class ReanchorPolicy {
  final int minQueryLen;
  final int maxMinQueryLen;
  final double maxDistRatio;
  final int fullQueryMaxLen;
  final int frontQueryMaxLen;
  final int tailQueryMaxLen;
  final int ambiguityWordGap;
  final int ambiguityDistGap;

  const ReanchorPolicy({
    this.minQueryLen = 8,
    this.maxMinQueryLen = 18,
    this.maxDistRatio = 0.22,
    this.fullQueryMaxLen = 64,
    this.frontQueryMaxLen = 36,
    this.tailQueryMaxLen = 28,
    this.ambiguityWordGap = 2,
    this.ambiguityDistGap = 3,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReanchorPolicy &&
          runtimeType == other.runtimeType &&
          minQueryLen == other.minQueryLen &&
          maxMinQueryLen == other.maxMinQueryLen &&
          maxDistRatio == other.maxDistRatio &&
          fullQueryMaxLen == other.fullQueryMaxLen &&
          frontQueryMaxLen == other.frontQueryMaxLen &&
          tailQueryMaxLen == other.tailQueryMaxLen &&
          ambiguityWordGap == other.ambiguityWordGap &&
          ambiguityDistGap == other.ambiguityDistGap;

  @override
  int get hashCode => Object.hash(
        minQueryLen,
        maxMinQueryLen,
        maxDistRatio,
        fullQueryMaxLen,
        frontQueryMaxLen,
        tailQueryMaxLen,
        ambiguityWordGap,
        ambiguityDistGap,
      );
}

class TrackerConfig {
  static const int defaultReanchorStallThreshold = 100;

  final RecitationSpeed recitationSpeed;
  final MatchingStrictness matchingStrictness;
  final MatchingPolicy? _policy;
  final CalibrationProfile? calibration;
  final bool enableAutoReanchor;
  final int reanchorStallThreshold;
  final ReanchorPolicy reanchor;
  final TajweedConfig tajweed;
  final bool enableDebugLogs;

  const TrackerConfig({
    this.recitationSpeed = RecitationSpeed.normal,
    this.matchingStrictness = MatchingStrictness.general,
    MatchingPolicy? policy,
    this.calibration,
    this.enableAutoReanchor = false,
    this.reanchorStallThreshold = defaultReanchorStallThreshold,
    this.reanchor = const ReanchorPolicy(),
    this.tajweed = const TajweedConfig(),
    this.enableDebugLogs = false,
  }) : _policy = policy;

  MatchingPolicy get policy {
    if (_policy != null) return _policy;
    if (calibration == null) {
      throw const QuranTarteelException(
        QuranTarteelErrorCode.missingCalibrationThreshold,
        'CalibrationProfile is required to build MatchingPolicy',
      );
    }
    return MatchingPolicy.fromCalibration(
      calibration!,
      strictness: matchingStrictness,
    );
  }

  /// Dynamic tail-wait duration derived directly from model chunk timing.
  double get trailingWaitSeconds {
    final double? wait = calibration?.derivedTrailingWaitSeconds;
    if (wait == null) {
      throw const QuranTarteelException(
        QuranTarteelErrorCode.missingCalibrationThreshold,
        'CalibrationProfile chunkMs is required to derive trailingWaitSeconds',
      );
    }
    return wait;
  }

  /// Strict preset for **professional or slow recitation**, or when **grading
  /// each word strictly** (exact consonants, tight vowel cap, Stage-2 Bayes-tie check).
  factory TrackerConfig.strict({
    RecitationSpeed speed = RecitationSpeed.normal,
    MatchingPolicy? policy,
    CalibrationProfile? calibration,
    bool enableAutoReanchor = false,
    int reanchorStallThreshold = defaultReanchorStallThreshold,
    ReanchorPolicy reanchor = const ReanchorPolicy(),
    TajweedConfig tajweed = const TajweedConfig(),
    bool enableDebugLogs = false,
  }) =>
      TrackerConfig(
        recitationSpeed: speed,
        matchingStrictness: MatchingStrictness.strict,
        policy: policy,
        calibration: calibration,
        enableAutoReanchor: enableAutoReanchor,
        reanchorStallThreshold: reanchorStallThreshold,
        reanchor: reanchor,
        tajweed: tajweed,
        enableDebugLogs: enableDebugLogs,
      );

  /// Default balanced preset for **normal, everyday recitation**.
  factory TrackerConfig.general({
    RecitationSpeed speed = RecitationSpeed.normal,
    MatchingPolicy? policy,
    CalibrationProfile? calibration,
    bool enableAutoReanchor = false,
    int reanchorStallThreshold = defaultReanchorStallThreshold,
    ReanchorPolicy reanchor = const ReanchorPolicy(),
    TajweedConfig tajweed = const TajweedConfig(),
    bool enableDebugLogs = false,
  }) =>
      TrackerConfig(
        recitationSpeed: speed,
        matchingStrictness: MatchingStrictness.general,
        policy: policy,
        calibration: calibration,
        enableAutoReanchor: enableAutoReanchor,
        reanchorStallThreshold: reanchorStallThreshold,
        reanchor: reanchor,
        tajweed: tajweed,
        enableDebugLogs: enableDebugLogs,
      );

  /// Forgiving (easy) preset for **very fast recitation** and **weaker or
  /// non-native accents** (widest edit caps, Stage-2 rejection disabled).
  factory TrackerConfig.beginner({
    RecitationSpeed speed = RecitationSpeed.normal,
    MatchingPolicy? policy,
    CalibrationProfile? calibration,
    bool enableAutoReanchor = false,
    int reanchorStallThreshold = defaultReanchorStallThreshold,
    ReanchorPolicy reanchor = const ReanchorPolicy(),
    TajweedConfig tajweed = const TajweedConfig(),
    bool enableDebugLogs = false,
  }) =>
      TrackerConfig(
        recitationSpeed: speed,
        matchingStrictness: MatchingStrictness.beginner,
        policy: policy,
        calibration: calibration,
        enableAutoReanchor: enableAutoReanchor,
        reanchorStallThreshold: reanchorStallThreshold,
        reanchor: reanchor,
        tajweed: tajweed,
        enableDebugLogs: enableDebugLogs,
      );

  TrackerConfig copyWith({
    RecitationSpeed? recitationSpeed,
    MatchingStrictness? matchingStrictness,
    MatchingPolicy? policy,
    CalibrationProfile? calibration,
    bool? enableAutoReanchor,
    int? reanchorStallThreshold,
    ReanchorPolicy? reanchor,
    TajweedConfig? tajweed,
    bool? enableDebugLogs,
  }) {
    return TrackerConfig(
      recitationSpeed: recitationSpeed ?? this.recitationSpeed,
      matchingStrictness: matchingStrictness ?? this.matchingStrictness,
      policy: policy ?? _policy,
      calibration: calibration ?? this.calibration,
      enableAutoReanchor: enableAutoReanchor ?? this.enableAutoReanchor,
      reanchorStallThreshold:
          reanchorStallThreshold ?? this.reanchorStallThreshold,
      reanchor: reanchor ?? this.reanchor,
      tajweed: tajweed ?? this.tajweed,
      enableDebugLogs: enableDebugLogs ?? this.enableDebugLogs,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrackerConfig &&
          runtimeType == other.runtimeType &&
          recitationSpeed == other.recitationSpeed &&
          matchingStrictness == other.matchingStrictness &&
          _policy == other._policy &&
          calibration == other.calibration &&
          enableAutoReanchor == other.enableAutoReanchor &&
          reanchorStallThreshold == other.reanchorStallThreshold &&
          reanchor == other.reanchor &&
          tajweed == other.tajweed &&
          enableDebugLogs == other.enableDebugLogs;

  @override
  int get hashCode => Object.hash(
        recitationSpeed,
        matchingStrictness,
        _policy,
        calibration,
        enableAutoReanchor,
        reanchorStallThreshold,
        reanchor,
        tajweed,
        enableDebugLogs,
      );
}
