// lib/src/calibration.dart
// Pure-Dart parser and typed model for Quran Lab `calibration.json` (v4.0+ / v4.1+).

import 'dart:convert';

import 'config.dart';

/// Error site categories calibrated in `calibration.json` (`contexts.<ctx>.sites`).
enum SiteErrorClass {
  vowelSub('vowel_sub'),
  shortToLong('short_to_long'),
  longToShort('long_to_short'),
  vowelDel('vowel_del'),
  vowelIns('vowel_ins'),
  consSub('cons_sub'),
  consDel('cons_del'),
  insertion('insertion');

  final String jsonKey;
  const SiteErrorClass(this.jsonKey);
}

/// Calibrated LLR thresholds in nats for a single site error class across presets.
class SiteCalibration {
  final bool enabled;
  final double? strict;
  final double? balanced;
  final double? sensitive;
  final double? verySensitive;

  const SiteCalibration({
    required this.enabled,
    this.strict,
    this.balanced,
    this.sensitive,
    this.verySensitive,
  });

  double? thresholdForPreset(String preset) => switch (preset) {
        'strict' => strict,
        'balanced' => balanced,
        'sensitive' => sensitive,
        'very_sensitive' => verySensitive,
        _ => null,
      };

  static SiteCalibration? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final status = raw['status'] as String?;
    final bool enabled = status == null || status != 'off';
    final thresh = raw['thresholds'];
    double? readNum(String k) {
      if (thresh is! Map) return null;
      final v = thresh[k];
      return v is num ? v.toDouble() : null;
    }

    return SiteCalibration(
      enabled: enabled,
      strict: readNum('strict'),
      balanced: readNum('balanced'),
      sensitive: readNum('sensitive'),
      verySensitive: readNum('very_sensitive'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SiteCalibration &&
          enabled == other.enabled &&
          strict == other.strict &&
          balanced == other.balanced &&
          sensitive == other.sensitive &&
          verySensitive == other.verySensitive;

  @override
  int get hashCode =>
      Object.hash(enabled, strict, balanced, sensitive, verySensitive);
}

/// Typed, Isolate-sendable calibration profile for one streaming context in `calibration.json`.
class CalibrationProfile {
  final String? modelId;
  final String contextId;
  final int? chunkMs;
  final String defaultPreset;

  // Dual-head fusion (`log_probs` + `inter1_log_probs`)
  final List<String> fusionHeads;
  final double defaultFusionWeight;
  final Map<String, double> fusionWeightsByClass;
  final double clipMin;
  final double clipMax;

  // Word-level calibrated thresholds (`score >= tau`)
  final bool wordValidated;
  final Map<String, double> wordPresetTaus;

  // Site-level calibrated thresholds (`LLR > threshold`)
  final Map<SiteErrorClass, SiteCalibration> sites;

  // Qalqalah threshold
  final double? qalqalahTau;
  final Map<String, double> qalqalahPresetTau;

  const CalibrationProfile({
    this.modelId,
    required this.contextId,
    this.chunkMs,
    this.defaultPreset = 'balanced',
    this.fusionHeads = const ['log_probs', 'inter1_log_probs'],
    this.defaultFusionWeight = 0.8,
    this.fusionWeightsByClass = const {'cons_sub': 0.5, 'cons_del': 0.5},
    this.clipMin = -30.0,
    this.clipMax = 30.0,
    this.wordValidated = true,
    this.wordPresetTaus = const {},
    this.sites = const {},
    this.qalqalahTau,
    this.qalqalahPresetTau = const {},
  });

  /// Parses `chunkMs` from context IDs like `c8_l64` (160ms), `c16_l64` (320ms), `c24_l72` (480ms),
  /// when not directly provided by `model.chunkMs()`.
  static int? parseChunkMs(String contextId) {
    final match = RegExp(r'^c(\d+)(?:_|$)').firstMatch(contextId);
    if (match != null) {
      final int? frames = int.tryParse(match.group(1)!);
      if (frames != null && frames > 0) {
        return frames * 20;
      }
    }
    return null;
  }

  /// Derives streaming tail wait before accepting incomplete trailing vowels/words
  /// from two model streaming chunks (`2 * chunkMs` in seconds).
  double? get derivedTrailingWaitSeconds =>
      (chunkMs != null && chunkMs! > 0) ? (chunkMs! * 2) / 1000.0 : null;

  double fusionWeightForClass(String cls) =>
      fusionWeightsByClass[cls] ?? defaultFusionWeight;

  /// Returns the calibrated `word.presets.<preset>.tau` for [strictness]
  /// (`strict` / `general` / `beginner`).
  double? wordTauForStrictness(MatchingStrictness strictness) =>
      wordPresetTaus[strictness.name];

  double? resolvedQalqalahTau([String? preset]) {
    final String key = preset ?? defaultPreset;
    return qalqalahPresetTau[key] ?? qalqalahTau;
  }

  /// Parses raw `calibration.json` text into a [CalibrationProfile] for [context]
  /// using `model.chunkMs()` when provided.
  static CalibrationProfile? tryParseJson(
    String jsonString, {
    String? context,
    int? chunkMs,
  }) {
    if (jsonString.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(jsonString);
      if (decoded is! Map) return null;
      return fromMap(
        decoded.cast<String, dynamic>(),
        context: context,
        chunkMs: chunkMs,
      );
    } catch (_) {
      return null;
    }
  }

  /// Parses a decoded `calibration.json` map into a [CalibrationProfile].
  static CalibrationProfile? fromMap(
    Map<String, dynamic> root, {
    String? context,
    int? chunkMs,
  }) {
    final rawContexts = root['contexts'];
    if (rawContexts is! Map || rawContexts.isEmpty) return null;

    final String? defCtx = root['default_context'] as String?;
    String? chosenCtx = (context != null && rawContexts.containsKey(context))
        ? context
        : (defCtx != null && rawContexts.containsKey(defCtx)
            ? defCtx
            : rawContexts.keys.whereType<String>().firstOrNull);
    if (chosenCtx == null || chosenCtx.isEmpty) return null;

    final ctxMap = rawContexts[chosenCtx];
    if (ctxMap is! Map) return null;

    final String defaultPreset =
        (root['default_preset'] as String?) ?? 'balanced';
    final String? modelId = root['model_id'] as String?;

    // Fusion
    List<String> fusionHeads = const ['log_probs', 'inter1_log_probs'];
    double defaultFusionA = 0.8;
    final Map<String, double> fusionA = {};
    double clipMin = -30.0;
    double clipMax = 30.0;
    final rawFusion = ctxMap['fusion'];
    if (rawFusion is Map) {
      final h = rawFusion['heads'];
      if (h is List) {
        final parsedHeads = h.whereType<String>().toList();
        if (parsedHeads.isNotEmpty) fusionHeads = List.unmodifiable(parsedHeads);
      }
      final rawA = rawFusion['a'];
      if (rawA is Map) {
        for (final e in rawA.entries) {
          if (e.key is String && e.value is num) {
            final v = (e.value as num).toDouble();
            if (e.key == 'default') {
              defaultFusionA = v;
            } else {
              fusionA[e.key as String] = v;
            }
          }
        }
      }
      final rawClip = rawFusion['clip'];
      if (rawClip is List && rawClip.length >= 2) {
        final c0 = rawClip[0];
        final c1 = rawClip[1];
        if (c0 is num && c1 is num && c0 < c1) {
          clipMin = c0.toDouble();
          clipMax = c1.toDouble();
        }
      }
    }

    // Word presets
    bool wordValidated = true;
    final Map<String, double> wordPresetTaus = {};
    final rawWord = ctxMap['word'];
    if (rawWord is Map) {
      final status = rawWord['status'] as String?;
      wordValidated = status == null || status != 'off';
      final rawPresets = rawWord['presets'];
      if (rawPresets is Map) {
        for (final e in rawPresets.entries) {
          if (e.key is String && e.value is Map) {
            final tau = (e.value as Map)['tau'];
            if (tau is num) {
              wordPresetTaus[e.key as String] = tau.toDouble();
            }
          }
        }
      }
    }

    // Sites
    final Map<SiteErrorClass, SiteCalibration> sites = {};
    final rawSites = ctxMap['sites'];
    if (rawSites is Map) {
      for (final cls in SiteErrorClass.values) {
        final parsed = SiteCalibration.fromJson(rawSites[cls.jsonKey]);
        if (parsed != null) sites[cls] = parsed;
      }
    }

    // Qalqalah
    final qalParsed = _parseBinaryTauBlock(
      ctxMap['qalqalah'] ?? (rawSites is Map ? rawSites['qalqalah'] : null),
    );

    final int? rawChunkMs =
        chunkMs ?? (ctxMap['chunk_ms'] is num ? (ctxMap['chunk_ms'] as num).toInt() : null);

    return CalibrationProfile(
      modelId: modelId,
      contextId: chosenCtx,
      chunkMs: (rawChunkMs != null && rawChunkMs > 0)
          ? rawChunkMs
          : parseChunkMs(chosenCtx),
      defaultPreset: defaultPreset,
      fusionHeads: fusionHeads,
      defaultFusionWeight: defaultFusionA,
      fusionWeightsByClass: Map.unmodifiable(fusionA),
      clipMin: clipMin,
      clipMax: clipMax,
      wordValidated: wordValidated,
      wordPresetTaus: Map.unmodifiable(wordPresetTaus),
      sites: Map.unmodifiable(sites),
      qalqalahTau: qalParsed.tau,
      qalqalahPresetTau: qalParsed.presetTau,
    );
  }

  static ({bool enabled, double? tau, Map<String, double> presetTau})
      _parseBinaryTauBlock(Object? raw) {
    if (raw is! Map) {
      return (enabled: false, tau: null, presetTau: const {});
    }
    final status = raw['status'] as String?;
    final bool enabled = status == null || status != 'off';
    final double? tau = raw['tau'] is num ? (raw['tau'] as num).toDouble() : null;
    final Map<String, double> presetTau = {};
    final pMap = raw['preset_tau'] ?? raw['thresholds'];
    if (pMap is Map) {
      for (final e in pMap.entries) {
        if (e.key is String && e.value is num) {
          presetTau[e.key as String] = (e.value as num).toDouble();
        }
      }
    }
    return (
      enabled: enabled,
      tau: tau,
      presetTau: Map.unmodifiable(presetTau),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CalibrationProfile &&
          modelId == other.modelId &&
          contextId == other.contextId &&
          chunkMs == other.chunkMs &&
          defaultPreset == other.defaultPreset &&
          defaultFusionWeight == other.defaultFusionWeight &&
          clipMin == other.clipMin &&
          clipMax == other.clipMax &&
          wordValidated == other.wordValidated &&
          qalqalahTau == other.qalqalahTau &&
          _listEq(fusionHeads, other.fusionHeads) &&
          _mapEq(fusionWeightsByClass, other.fusionWeightsByClass) &&
          _mapEq(wordPresetTaus, other.wordPresetTaus) &&
          _mapEq(sites, other.sites) &&
          _mapEq(qalqalahPresetTau, other.qalqalahPresetTau);

  @override
  int get hashCode => Object.hash(
        modelId,
        contextId,
        chunkMs,
        defaultPreset,
        defaultFusionWeight,
        clipMin,
        clipMax,
        wordValidated,
        qalqalahTau,
        Object.hashAll(fusionHeads),
        Object.hashAllUnordered(wordPresetTaus.entries.map((e) => Object.hash(e.key, e.value))),
        Object.hashAllUnordered(sites.entries.map((e) => Object.hash(e.key, e.value))),
      );

  static bool _listEq<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _mapEq<K, V>(Map<K, V> a, Map<K, V> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }
}
