// lib/src/calibration.dart
// Pure-Dart parser and typed model for Quran Lab `calibration.json` (v4.0+ / v4.1+).

import 'dart:convert';

/// Typed, Isolate-sendable calibration profile for one streaming context in `calibration.json`.
class CalibrationProfile {
  final String? modelId;
  final String contextId;
  final int? chunkMs;
  final String defaultPreset;

  // Qalqalah threshold
  final double? qalqalahTau;
  final Map<String, double> qalqalahPresetTau;

  const CalibrationProfile({
    this.modelId,
    required this.contextId,
    this.chunkMs,
    this.defaultPreset = 'balanced',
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
    final rawSites = ctxMap['sites'];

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
          qalqalahTau == other.qalqalahTau &&
          _mapEq(qalqalahPresetTau, other.qalqalahPresetTau);

  @override
  int get hashCode => Object.hash(
        modelId,
        contextId,
        chunkMs,
        defaultPreset,
        qalqalahTau,
        Object.hashAllUnordered(
          qalqalahPresetTau.entries.map((e) => Object.hash(e.key, e.value)),
        ),
      );

  static bool _mapEq<K, V>(Map<K, V> a, Map<K, V> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }
}
