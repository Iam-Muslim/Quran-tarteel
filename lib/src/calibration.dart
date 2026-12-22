// lib/src/calibration.dart
// Pure-Dart parser and typed model for Quran Lab `calibration.json` (v4.2+ schema).

import 'dart:convert';

/// Typed, Isolate-sendable calibration profile for one streaming context in `calibration.json`.
class CalibrationProfile {
  final String? modelId;
  final String contextId;
  final String? defaultPreset;
  final Map<String, double> qalqalahPresetTau;

  // Qalqalah threshold
  final double? qalqalahTau;

  const CalibrationProfile({
    this.modelId,
    required this.contextId,
    this.defaultPreset,
    this.qalqalahTau,
    this.qalqalahPresetTau = const {},
  });

  double? resolvedQalqalahTau([String? preset]) {
    final String? key = preset ?? defaultPreset;
    if (key != null && qalqalahPresetTau.containsKey(key)) {
      return qalqalahPresetTau[key];
    }
    if (preset != null && qalqalahPresetTau.isNotEmpty) {
      return null;
    }
    return qalqalahTau;
  }

  /// Parses raw `calibration.json` text into a [CalibrationProfile] for [context].
  static CalibrationProfile? tryParseJson(
    String jsonString, {
    String? context,
  }) {
    if (jsonString.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(jsonString);
      if (decoded is! Map) return null;
      return fromMap(
        decoded.cast<String, dynamic>(),
        context: context,
      );
    } catch (_) {
      return null;
    }
  }

  /// Parses a decoded `calibration.json` map into a [CalibrationProfile].
  static CalibrationProfile? fromMap(
    Map<String, dynamic> root, {
    String? context,
  }) {
    final rawContexts = root['contexts'];
    if (rawContexts is! Map || rawContexts.isEmpty) return null;

    final String? defCtx = root['default_context'] as String?;
    final String? chosenCtx =
        (context != null && rawContexts.containsKey(context))
            ? context
            : (context == null &&
                    defCtx != null &&
                    rawContexts.containsKey(defCtx))
                ? defCtx
                : null;
    if (chosenCtx == null || chosenCtx.isEmpty) return null;

    final ctxMap = rawContexts[chosenCtx];
    if (ctxMap is! Map) return null;

    final String? defaultPreset = root['default_preset'] as String?;
    final String? modelId = root['model_id'] as String?;

    // Qalqalah sits directly under contexts.<ctx>.qalqalah (not under sites).
    final qalParsed = _parseQalqalahBlock(ctxMap['qalqalah']);

    return CalibrationProfile(
      modelId: modelId,
      contextId: chosenCtx,
      defaultPreset: defaultPreset,
      qalqalahTau: qalParsed.tau,
      qalqalahPresetTau: qalParsed.presetTau,
    );
  }

  static ({double? tau, Map<String, double> presetTau}) _parseQalqalahBlock(
    Object? raw,
  ) {
    if (raw is! Map || raw['status'] == 'off') {
      return (tau: null, presetTau: const {});
    }
    final double? tau = raw['tau'] is num ? (raw['tau'] as num).toDouble() : null;
    final Map<String, double> presetTau = {};
    final pMap = raw['preset_tau'];
    if (pMap is Map) {
      for (final e in pMap.entries) {
        if (e.key is String && e.value is num) {
          presetTau[e.key as String] = (e.value as num).toDouble();
        }
      }
    }
    return (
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
          defaultPreset == other.defaultPreset &&
          qalqalahTau == other.qalqalahTau &&
          _mapEq(qalqalahPresetTau, other.qalqalahPresetTau);

  @override
  int get hashCode => Object.hash(
        modelId,
        contextId,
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
