// lib/src/config.dart
// Pure-Dart configuration models for DTW alignment, auto-reanchor, and Tajweed verification.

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

/// Matching presets aligned with `MatchingStrictness`.
///
/// Choose the preset that fits your reciter and grading goal:
/// - [general] (normal — default): Best for **normal, everyday recitation**.
///   Balanced edit tolerance.
/// - [strict]: Best for **professional or slow recitation**, or when **grading
///   each word strictly**. Requires exact consonants and vowels
///   (`maxConsonantEdits: 0`, `maxVowelEdits: 0`). Only the last short vowel
///   may be dropped, when the reader stops.
///
/// Note: Keep [MatchingStrictness] separate from [RecitationSpeed] (`slow`,
/// `normal`, `fast`), which controls Tajweed harakat duration thresholds.
enum MatchingStrictness {
  /// `strict`: for professional or slow recitation, or strict word-by-word grading.
  /// Requires exact consonants and vowels.
  strict,

  /// `general`: default balanced preset for normal, everyday recitation.
  general,
}

class MatchingPolicy {
  final int maxConsonantEdits;
  final int maxVowelEdits;

  /// Maximum words to look ahead when matching after a skipped word.
  /// Set to `0` to disable forward lookahead skipping.
  final int maxLookaheadWords;

  /// Maximum words to look back for local lookback (needs about six
  /// consonants in a row that fit, and prefers forward matches in scope).
  ///
  /// Recommended: set to `0` (disabled) for predictable forward-only tracking
  /// without automatic backward jumps or cleared highlights.
  final int maxLookbackWords;

  /// Verdicts eligible as local lookback targets.
  ///
  /// Defaults to `{skipped, tajweedWarning}` (red and tajweed only). Consumers
  /// may choose:
  /// - `{WordEvaluationVerdict.skipped, WordEvaluationVerdict.tajweedWarning}`:
  ///   red (skipped) and tajweed warnings only (default)
  /// - `{WordEvaluationVerdict.skipped}`: red (skipped) words only
  /// - `{WordEvaluationVerdict.tajweedWarning}`: tajweed warnings only
  /// - `{WordEvaluationVerdict.skipped, WordEvaluationVerdict.tajweedWarning,
  ///   WordEvaluationVerdict.correct}`: all verdicts including green
  /// - `{}`: disabled
  final Set<WordEvaluationVerdict> lookbackTargetVerdicts;
  final double vowelEditCost;
  final double vowelSubCost;
  final double longToShortCost;
  final double consonantEditCost;
  final double maxTotalCost;

  const MatchingPolicy({
    this.maxConsonantEdits = 3,
    this.maxVowelEdits = 2,
    this.maxLookaheadWords = 3,
    this.maxLookbackWords = 8,
    this.lookbackTargetVerdicts = const {
      WordEvaluationVerdict.skipped,
      WordEvaluationVerdict.tajweedWarning,
    },
    this.vowelEditCost = 1.35,
    this.vowelSubCost = 0.65,
    this.longToShortCost = 0.70,
    this.consonantEditCost = 2.25,
    this.maxTotalCost = 6.5,
  });

  double get resolvedPrefixSkipPenalty => consonantEditCost * 0.5;

  /// Builds the DP matching policy for the given preset:
  /// - `strict`: professional/slow recitation or strict word grading (exact
  ///   consonants and vowels).
  /// - `general`: normal everyday recitation (balanced edits).
  factory MatchingPolicy.fromStrictness(MatchingStrictness strictness) =>
      strictness == MatchingStrictness.strict
          ? const MatchingPolicy(
              maxConsonantEdits: 0,
              maxVowelEdits: 0,
              maxTotalCost: 0.0,
            )
          : const MatchingPolicy();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MatchingPolicy &&
          runtimeType == other.runtimeType &&
          maxConsonantEdits == other.maxConsonantEdits &&
          maxVowelEdits == other.maxVowelEdits &&
          maxLookaheadWords == other.maxLookaheadWords &&
          maxLookbackWords == other.maxLookbackWords &&
          lookbackTargetVerdicts.length == other.lookbackTargetVerdicts.length &&
          lookbackTargetVerdicts.containsAll(other.lookbackTargetVerdicts) &&
          vowelEditCost == other.vowelEditCost &&
          vowelSubCost == other.vowelSubCost &&
          longToShortCost == other.longToShortCost &&
          consonantEditCost == other.consonantEditCost &&
          maxTotalCost == other.maxTotalCost;

  @override
  int get hashCode => Object.hash(
        maxConsonantEdits,
        maxVowelEdits,
        maxLookaheadWords,
        maxLookbackWords,
        Object.hashAllUnordered(lookbackTargetVerdicts),
        vowelEditCost,
        vowelSubCost,
        longToShortCost,
        consonantEditCost,
        maxTotalCost,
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
  final bool allowBackward;

  const ReanchorPolicy({
    this.minQueryLen = 8,
    this.maxMinQueryLen = 18,
    this.maxDistRatio = 0.22,
    this.fullQueryMaxLen = 64,
    this.frontQueryMaxLen = 36,
    this.tailQueryMaxLen = 28,
    this.ambiguityWordGap = 2,
    this.ambiguityDistGap = 3,
    this.allowBackward = true,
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
          ambiguityDistGap == other.ambiguityDistGap &&
          allowBackward == other.allowBackward;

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
        allowBackward,
      );
}

class TrackerConfig {
  static const int defaultReanchorStallThreshold = 100;

  final RecitationSpeed recitationSpeed;
  final MatchingStrictness matchingStrictness;
  final MatchingPolicy? _policy;
  final bool enableAutoReanchor;
  final int reanchorStallThreshold;
  final ReanchorPolicy reanchor;
  final TajweedConfig tajweed;
  final bool enableDebugLogs;

  const TrackerConfig({
    this.recitationSpeed = RecitationSpeed.normal,
    this.matchingStrictness = MatchingStrictness.general,
    MatchingPolicy? policy,
    this.enableAutoReanchor = false,
    this.reanchorStallThreshold = defaultReanchorStallThreshold,
    this.reanchor = const ReanchorPolicy(),
    this.tajweed = const TajweedConfig(),
    this.enableDebugLogs = false,
  }) : _policy = policy;

  /// The limits in use: the `policy` that was passed, or else the preset of
  /// [matchingStrictness]. `strict` never allows a wrong letter or vowel,
  /// whatever the passed policy says; the rest of it still counts.
  MatchingPolicy get policy {
    final own = _policy;
    if (own == null) return MatchingPolicy.fromStrictness(matchingStrictness);
    if (matchingStrictness != MatchingStrictness.strict) return own;
    return MatchingPolicy(
      maxConsonantEdits: 0,
      maxVowelEdits: 0,
      maxLookaheadWords: own.maxLookaheadWords,
      maxLookbackWords: own.maxLookbackWords,
      lookbackTargetVerdicts: own.lookbackTargetVerdicts,
      vowelEditCost: own.vowelEditCost,
      vowelSubCost: own.vowelSubCost,
      longToShortCost: own.longToShortCost,
      consonantEditCost: own.consonantEditCost,
      maxTotalCost: 0.0,
    );
  }

  /// Default balanced preset for **normal, everyday recitation**.
  factory TrackerConfig.general({
    RecitationSpeed speed = RecitationSpeed.normal,
    MatchingPolicy? policy,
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
        enableAutoReanchor,
        reanchorStallThreshold,
        reanchor,
        tajweed,
        enableDebugLogs,
      );
}
