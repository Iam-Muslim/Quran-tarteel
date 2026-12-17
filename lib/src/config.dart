// lib/src/config.dart
// Pure-Dart configuration models for DTW alignment, auto-reanchor, and Tajweed verification.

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

enum MatchingStrictness {
  easy,
  normal,
  hard,
}

class MatchingPolicy {
  final double minAcousticProb;
  final double skipMinAcousticProb;
  final double lowConfThreshold;
  final int maxConsonantEdits;
  final int maxVowelEdits;
  final int maxRepeatedConsonants;
  final int maxSkipWords;
  final double vowelEditCost;
  final double standardInsertionCost;
  final double standardDeletionCost;
  final double maxTokenDurationAllowed;
  final bool allowEdgeConsonantDeletion;
  final bool allowInsertedConsonant;
  final bool allowShortVowelSub;

  const MatchingPolicy({
    this.minAcousticProb = 0.025,
    this.skipMinAcousticProb = 0.06,
    this.lowConfThreshold = 0.40,
    this.maxConsonantEdits = 1,
    this.maxVowelEdits = 3,
    this.maxRepeatedConsonants = 2,
    this.maxSkipWords = 2,
    this.vowelEditCost = 0.25,
    this.standardInsertionCost = 0.95,
    this.standardDeletionCost = 1.15,
    this.maxTokenDurationAllowed = 2.5,
    this.allowEdgeConsonantDeletion = true,
    this.allowInsertedConsonant = true,
    this.allowShortVowelSub = true,
  });

  bool get isExactMatch => maxConsonantEdits == 0 && maxVowelEdits == 0;

  factory MatchingPolicy.fromStrictness(MatchingStrictness strictness) =>
      switch (strictness) {
        MatchingStrictness.easy => const MatchingPolicy(
            minAcousticProb: 0.005,
            skipMinAcousticProb: 0.02,
            lowConfThreshold: 0.55,
            maxConsonantEdits: 2,
            maxVowelEdits: 5,
            maxRepeatedConsonants: 3,
            maxSkipWords: 3,
            vowelEditCost: 0.20,
            standardInsertionCost: 1.05,
            standardDeletionCost: 1.20,
            maxTokenDurationAllowed: 3.0,
            allowEdgeConsonantDeletion: true,
            allowInsertedConsonant: true,
            allowShortVowelSub: true,
          ),
        MatchingStrictness.normal => const MatchingPolicy(),
        MatchingStrictness.hard => const MatchingPolicy(
            minAcousticProb: 1.00,
            skipMinAcousticProb: 1.00,
            lowConfThreshold: 0.0,
            maxConsonantEdits: 0,
            maxVowelEdits: 0,
            maxRepeatedConsonants: 0,
            maxSkipWords: 1,
            vowelEditCost: 0.30,
            standardInsertionCost: 1.00,
            standardDeletionCost: 1.00,
            maxTokenDurationAllowed: 2.0,
            allowEdgeConsonantDeletion: false,
            allowInsertedConsonant: false,
            allowShortVowelSub: false,
          ),
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MatchingPolicy &&
          runtimeType == other.runtimeType &&
          minAcousticProb == other.minAcousticProb &&
          skipMinAcousticProb == other.skipMinAcousticProb &&
          lowConfThreshold == other.lowConfThreshold &&
          maxConsonantEdits == other.maxConsonantEdits &&
          maxVowelEdits == other.maxVowelEdits &&
          maxRepeatedConsonants == other.maxRepeatedConsonants &&
          maxSkipWords == other.maxSkipWords &&
          vowelEditCost == other.vowelEditCost &&
          standardInsertionCost == other.standardInsertionCost &&
          standardDeletionCost == other.standardDeletionCost &&
          maxTokenDurationAllowed == other.maxTokenDurationAllowed &&
          allowEdgeConsonantDeletion == other.allowEdgeConsonantDeletion &&
          allowInsertedConsonant == other.allowInsertedConsonant &&
          allowShortVowelSub == other.allowShortVowelSub;

  @override
  int get hashCode => Object.hash(
        minAcousticProb,
        skipMinAcousticProb,
        lowConfThreshold,
        maxConsonantEdits,
        maxVowelEdits,
        maxRepeatedConsonants,
        maxSkipWords,
        vowelEditCost,
        standardInsertionCost,
        standardDeletionCost,
        maxTokenDurationAllowed,
        allowEdgeConsonantDeletion,
        allowInsertedConsonant,
        allowShortVowelSub,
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
  final bool enableAutoReanchor;
  final int reanchorStallThreshold;
  final ReanchorPolicy reanchor;
  final TajweedConfig tajweed;
  final bool enableDebugLogs;

  const TrackerConfig({
    this.recitationSpeed = RecitationSpeed.normal,
    this.matchingStrictness = MatchingStrictness.normal,
    MatchingPolicy? policy,
    this.enableAutoReanchor = false,
    this.reanchorStallThreshold = defaultReanchorStallThreshold,
    this.reanchor = const ReanchorPolicy(),
    this.tajweed = const TajweedConfig(),
    this.enableDebugLogs = false,
  }) : _policy = policy;

  MatchingPolicy get policy =>
      _policy ?? MatchingPolicy.fromStrictness(matchingStrictness);

  factory TrackerConfig.normal({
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
        matchingStrictness: MatchingStrictness.normal,
        policy: policy,
        enableAutoReanchor: enableAutoReanchor,
        reanchorStallThreshold: reanchorStallThreshold,
        reanchor: reanchor,
        tajweed: tajweed,
        enableDebugLogs: enableDebugLogs,
      );

  factory TrackerConfig.fast({
    MatchingPolicy? policy,
    bool enableAutoReanchor = true,
    int reanchorStallThreshold = defaultReanchorStallThreshold,
    ReanchorPolicy reanchor = const ReanchorPolicy(),
    TajweedConfig tajweed = const TajweedConfig(),
    bool enableDebugLogs = false,
  }) =>
      TrackerConfig(
        recitationSpeed: RecitationSpeed.fast,
        matchingStrictness: MatchingStrictness.easy,
        policy: policy,
        enableAutoReanchor: enableAutoReanchor,
        reanchorStallThreshold: reanchorStallThreshold,
        reanchor: reanchor,
        tajweed: tajweed,
        enableDebugLogs: enableDebugLogs,
      );

  factory TrackerConfig.easy({
    RecitationSpeed speed = RecitationSpeed.fast,
    MatchingPolicy? policy,
    bool enableAutoReanchor = false,
    int reanchorStallThreshold = defaultReanchorStallThreshold,
    ReanchorPolicy reanchor = const ReanchorPolicy(),
    TajweedConfig tajweed = const TajweedConfig(),
    bool enableDebugLogs = false,
  }) =>
      TrackerConfig(
        recitationSpeed: speed,
        matchingStrictness: MatchingStrictness.easy,
        policy: policy,
        enableAutoReanchor: enableAutoReanchor,
        reanchorStallThreshold: reanchorStallThreshold,
        reanchor: reanchor,
        tajweed: tajweed,
        enableDebugLogs: enableDebugLogs,
      );

  factory TrackerConfig.strict({
    RecitationSpeed speed = RecitationSpeed.slow,
    MatchingPolicy? policy,
    bool enableAutoReanchor = false,
    int reanchorStallThreshold = defaultReanchorStallThreshold,
    ReanchorPolicy reanchor = const ReanchorPolicy(),
    TajweedConfig tajweed = const TajweedConfig(),
    bool enableDebugLogs = false,
  }) =>
      TrackerConfig(
        recitationSpeed: speed,
        matchingStrictness: MatchingStrictness.hard,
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
