// lib/src/sdk_bridge.dart
// Direct, zero-fallback bridge from quranlab_tajweedformer SDK outputs to TranscriptionResult.

import 'dart:async';
import 'dart:math';

import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

import 'calibration.dart';
import 'core_types.dart';

/// Callback invoked when a bound SDK session or runner emits a stream error.
typedef TajweedSessionErrorCallback = void Function(
  Object error,
  StackTrace stackTrace,
);

/// Stateless/per-take extractor that converts [TajweedChunk] and [TajweedHeads]
/// outputs from `quranlab_tajweedformer` into [TranscriptionResult]s without owning
/// client/model lifecycles or swallowing SDK errors.
class TajweedTakeDecoder {
  static const int defaultTopK = 8;
  static const double defaultMinKeepProb = 0.005;

  /// Active heads: `log_probs` (word matching & token decoding),
  /// `attr_qalqalah` (Tajweed Qalqalah), and `conf` (per-token confidence).
  static const List<String> activeHeads = <String>[
    'log_probs',
    'attr_qalqalah',
    'conf',
  ];

  /// Minimal heads for word tracking without Tajweed attribute heads.
  static const List<String> wordOnlyHeads = <String>[
    'log_probs',
    'conf',
  ];

  final TajweedTokens vocab;
  final bool requireQalqalahHead;
  final double minKeepProb;

  final List<double> _qalqalahFrameProbs = [];
  final List<bool> _qalqalahFrameCovered = [];
  final List<({String name, int firstMs, int lastMs, Map<String, double> probs})>
      _altProbs = [];
  int? _qalqalahFrameMs;
  int _lastChunkFirstFrame = -1;

  TajweedTakeDecoder({
    required this.vocab,
    this.requireQalqalahHead = true,
    this.minKeepProb = defaultMinKeepProb,
  }) {
    if (vocab.names.isEmpty) {
      throw const QuranTarteelException(
        QuranTarteelErrorCode.invalidReferenceData,
      );
    }
    if (minKeepProb < 0.0 || minKeepProb > 1.0 || minKeepProb.isNaN) {
      throw RangeError.range(minKeepProb, 0, 1, 'minKeepProb');
    }
  }

  /// Resolves the typed [CalibrationProfile] from `model.calibration` for
  /// [context] (defaulting to `model.defaultContext` then
  /// `calibration.defaultContext`), or returns `null`.
  static CalibrationProfile? resolveCalibrationProfile(
    TajweedModel model, {
    String? context,
  }) {
    final cal = model.calibration;
    if (cal == null) return null;
    final String? ctx = (context != null && context.isNotEmpty)
        ? context
        : (model.defaultContext.isNotEmpty
            ? model.defaultContext
            : cal.defaultContext);
    return CalibrationProfile.tryParseJson(cal.json, context: ctx);
  }

  /// Resolves the Qalqalah threshold from `model.calibration`, or returns
  /// `null` when unavailable for the target context/preset.
  static double? resolveValidatedQalqalahTau(
    TajweedModel model, {
    String? context,
    String? preset,
  }) =>
      resolveCalibrationProfile(model, context: context)
          ?.resolvedQalqalahTau(preset ?? model.calibration?.defaultPreset);

  /// Clears per-take frame caches (e.g. before a new take or backend reset).
  void resetTake() {
    _qalqalahFrameProbs.clear();
    _qalqalahFrameCovered.clear();
    _altProbs.clear();
    _qalqalahFrameMs = null;
    _lastChunkFirstFrame = -1;
  }

  /// Decodes a streaming [TajweedChunk] into a [TranscriptionResult].
  TranscriptionResult decodeChunk(
    TajweedChunk chunk, {
    int streamEpoch = 0,
  }) {
    if (chunk.firstFrame <= _lastChunkFirstFrame) {
      if (chunk.firstFrame == 0) {
        _qalqalahFrameProbs.clear();
        _qalqalahFrameCovered.clear();
        _altProbs.clear();
      } else {
        final logProbsHead = chunk.heads['log_probs'];
        if (logProbsHead != null && logProbsHead.frameMs > 0) {
          final int baseMs = logProbsHead.frameMs;
          final int qalMs = _qalqalahFrameMs ?? 0;
          if (qalMs > 0) {
            final int trimQal = (chunk.firstFrame * baseMs) ~/ qalMs;
            if (_qalqalahFrameProbs.length > trimQal) {
              _qalqalahFrameProbs.removeRange(
                  trimQal, _qalqalahFrameProbs.length);
            }
            if (_qalqalahFrameCovered.length > trimQal) {
              _qalqalahFrameCovered.removeRange(
                  trimQal, _qalqalahFrameCovered.length);
            }
          }
        }
        final int keepTokens = chunk.decoded.tokens
            .takeWhile((t) => t.lastMs < chunk.startMs)
            .length;
        if (_altProbs.length > keepTokens) {
          _altProbs.removeRange(keepTokens, _altProbs.length);
        }
      }
    }
    _lastChunkFirstFrame = chunk.firstFrame;

    return _decode(
      decoded: chunk.decoded,
      heads: chunk.heads,
      startMs: chunk.startMs,
      firstFrame: chunk.firstFrame,
      streamEpoch: streamEpoch,
      speech: chunk.speech,
    );
  }

  /// Decodes final [TajweedHeads] returned by `TajweedSession.finish()`.
  TranscriptionResult decodeFinishedHeads(
    TajweedHeads heads, {
    int streamEpoch = 0,
  }) {
    resetTake();
    final decoded = heads.decoded();
    final logProbsHead = heads['log_probs'];
    if (logProbsHead == null || logProbsHead.frameMs <= 0) {
      throw const QuranTarteelException(
        QuranTarteelErrorCode.missingAcousticHead,
      );
    }
    return _decode(
      decoded: decoded,
      heads: heads,
      startMs: 0,
      firstFrame: 0,
      streamEpoch: streamEpoch,
      speech: false,
    );
  }

  TranscriptionResult _decode({
    required TajweedDecoded decoded,
    required TajweedHeads heads,
    required int startMs,
    required int firstFrame,
    required int streamEpoch,
    required bool speech,
  }) {
    final TajweedHead? logProbsHead = heads['log_probs'];
    if (logProbsHead == null || logProbsHead.frameMs <= 0) {
      throw const QuranTarteelException(
        QuranTarteelErrorCode.missingAcousticHead,
      );
    }
    final int baseFrameMs = logProbsHead.frameMs;
    final TajweedHead? qalqalahHead = heads['attr_qalqalah'];

    if (requireQalqalahHead) {
      if (qalqalahHead == null ||
          qalqalahHead.classes < 3 ||
          qalqalahHead.frameMs <= 0 ||
          (qalqalahHead.frames <= 0 && decoded.tokens.isNotEmpty)) {
        throw const QuranTarteelException(
          QuranTarteelErrorCode.missingAcousticHead,
        );
      }
    }

    if (qalqalahHead != null &&
        qalqalahHead.frames > 0 &&
        qalqalahHead.classes >= 3 &&
        qalqalahHead.frameMs > 0) {
      final int frameMs = qalqalahHead.frameMs;
      _qalqalahFrameMs = frameMs;
      final int chunkOffset = (firstFrame * baseFrameMs) ~/ frameMs;
      final int needed = chunkOffset + qalqalahHead.frames;
      while (_qalqalahFrameProbs.length < needed) {
        _qalqalahFrameProbs.add(0.0);
        _qalqalahFrameCovered.add(false);
      }
      for (int f = 0; f < qalqalahHead.frames; f++) {
        _qalqalahFrameProbs[chunkOffset + f] =
            qalqalahHead.at(f, 1) + qalqalahHead.at(f, 2);
        _qalqalahFrameCovered[chunkOffset + f] = true;
      }
      if (_qalqalahFrameProbs.length > needed) {
        _qalqalahFrameProbs.removeRange(needed, _qalqalahFrameProbs.length);
        _qalqalahFrameCovered.removeRange(needed, _qalqalahFrameCovered.length);
      }
    }

    final int count = decoded.tokens.length;
    final List<String> tokenStrings = [];
    final List<double> timestamps = [];
    final List<double> tokenDurations = [];
    final List<TokenNeuralAcoustics> tokenAcoustics = [];

    for (int i = 0; i < count; i++) {
      final token = decoded.tokens[i];
      if (token.id == vocab.wordBar ||
          token.id == vocab.blank ||
          PhoneticSymbols.isControlToken(token.name)) {
        continue;
      }

      final int? qalMs = qalqalahHead?.frameMs ?? _qalqalahFrameMs;
      final bool hasQalFrames = qalqalahHead != null && qalqalahHead.frames > 0;
      final qal =
          (qalMs != null && _qalqalahFrameProbs.isNotEmpty)
              ? extractTokenQalqalah(
                  tokenIndex: i,
                  tokens: decoded.tokens,
                  frameProbs: _qalqalahFrameProbs,
                  frameCovered: _qalqalahFrameCovered,
                  frameMs: qalMs,
                  baseFrameMs: baseFrameMs,
                )
              : null;

      Map<String, double> altProbs = const {};
      final cached = i < _altProbs.length ? _altProbs[i] : null;
      if (cached != null &&
          token.lastMs < startMs &&
          cached.name == token.name &&
          cached.firstMs == token.firstMs &&
          cached.lastMs == token.lastMs) {
        altProbs = cached.probs;
      } else {
        altProbs = extractTokenAltProbs(
          token: token,
          frames: decoded.frames,
          vocabNames: vocab.names,
          blankId: vocab.blank,
          wordBarId: vocab.wordBar,
          minKeepProb: minKeepProb,
          frameMs: baseFrameMs,
        );
        while (_altProbs.length <= i) {
          _altProbs.add(
            const (
              name: '',
              firstMs: -1,
              lastMs: -1,
              probs: <String, double>{},
            ),
          );
        }
        _altProbs[i] = (
          name: token.name,
          firstMs: token.firstMs,
          lastMs: token.lastMs,
          probs: altProbs,
        );
      }

      tokenStrings.add(token.name);
      timestamps.add((token.lastMs + baseFrameMs) / 1000.0);
      tokenDurations.add((token.lastMs + baseFrameMs - token.firstMs) / 1000.0);
      tokenAcoustics.add(
        TokenNeuralAcoustics(
          qalqalahScore: qal?.score,
          isQalqalahComplete: qal?.isComplete ?? false,
          hasQalqalahGap:
              (qal?.hasGap ?? true) ||
              (!hasQalFrames && !(qal?.isComplete ?? false)),
          altProbs: altProbs,
        ),
      );
    }
    if (_altProbs.length > count) {
      _altProbs.removeRange(count, _altProbs.length);
    }

    return TranscriptionResult(
      text: tokenStrings.join(''),
      isFinal: decoded.isFinal,
      startTime: startMs,
      tokens: tokenStrings,
      timestamps: timestamps,
      durations: tokenDurations,
      neuralAcoustics: tokenAcoustics,
      streamEpoch: streamEpoch,
      speech: speech,
    );
  }

  /// Extracts `P(burst) = sum(attr_qalqalah[:,1] + attr_qalqalah[:,2]) / windowFrames`
  /// over the `240 ms` window `[e+2, e+14)` (at 20 ms/frame) following token end `e`,
  /// tracking per-frame coverage so gapped or incomplete windows return
  /// `score: null` and `isComplete: false`.
  static ({
    double? score,
    int coveredFrames,
    int expectedFrames,
    bool isComplete,
    bool hasGap,
  }) extractTokenQalqalah({
    required int tokenIndex,
    required List<TajweedToken> tokens,
    required List<double> frameProbs,
    required List<bool> frameCovered,
    required int frameMs,
    required int baseFrameMs,
  }) {
    if (frameMs <= 0 || baseFrameMs <= 0) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.missingAcousticHead,
        'Invalid frameMs ($frameMs) or baseFrameMs ($baseFrameMs)',
      );
    }
    const int qalqalahWindowMs = 240;
    final int windowFrames = max(1, qalqalahWindowMs ~/ frameMs);
    if (tokenIndex < 0 || tokenIndex >= tokens.length || frameProbs.isEmpty) {
      return (
        score: null,
        coveredFrames: 0,
        expectedFrames: windowFrames,
        isComplete: false,
        hasGap: false,
      );
    }
    final TajweedToken token = tokens[tokenIndex];
    final int winStart = ((token.lastMs + baseFrameMs) ~/ frameMs) + 2;
    if (winStart >= frameProbs.length) {
      return (
        score: null,
        coveredFrames: 0,
        expectedFrames: windowFrames,
        isComplete: false,
        hasGap: false,
      );
    }

    final int targetWinEnd = winStart + windowFrames;
    final int winEnd = min(frameProbs.length, targetWinEnd);

    double sum = 0.0;
    int covered = 0;
    bool hasGap = false;
    for (int f = winStart; f < winEnd; f++) {
      final bool isCovered = f < frameCovered.length && frameCovered[f];
      if (!isCovered) {
        hasGap = true;
        continue;
      }
      sum += frameProbs[f];
      covered++;
    }

    final bool reachedTargetEnd = frameProbs.length >= targetWinEnd;
    final bool isComplete =
        reachedTargetEnd && !hasGap && covered == windowFrames;
    return (
      score: isComplete ? (sum / windowFrames) : null,
      coveredFrames: covered,
      expectedFrames: windowFrames,
      isComplete: isComplete,
      hasGap: hasGap,
    );
  }

  /// Extracts peak per-token probabilities `[0.0, 1.0]` over [token]'s active
  /// frames directly from SDK `frames` (`topK`/`topKLogProbs`), keyed by exact
  /// model token name (`"aa"`, `"a"`, `"ii"`, `"i"`, `"uu"`, `"u"`, consonants).
  static Map<String, double> extractTokenAltProbs({
    required TajweedToken token,
    required List<TajweedFrame> frames,
    required List<String> vocabNames,
    required int blankId,
    int? wordBarId,
    double minKeepProb = defaultMinKeepProb,
    required int frameMs,
  }) {
    if (frameMs <= 0) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.missingAcousticHead,
        'Invalid frameMs ($frameMs)',
      );
    }
    if (frames.isEmpty) return const {};
    final Map<String, double> result = <String, double>{};
    final int fStart = max(0, token.firstMs ~/ frameMs);
    final int fEnd =
        min(frames.length - 1, max(fStart, token.lastMs ~/ frameMs));

    for (int f = fStart; f <= fEnd; f++) {
      final frame = frames[f];
      if (frame.topK.length != frame.topKLogProbs.length) {
        throw QuranTarteelException(
          QuranTarteelErrorCode.missingAcousticHead,
          'Mismatched topK (${frame.topK.length}) and topKLogProbs '
          '(${frame.topKLogProbs.length}) at frame $f',
        );
      }
      for (int k = 0; k < frame.topK.length; k++) {
        final int clsId = frame.topK[k];
        if (clsId == blankId || clsId == wordBarId) continue;
        if (clsId < 0 || clsId >= vocabNames.length) continue;
        final String name = vocabNames[clsId];
        if (PhoneticSymbols.isControlToken(name)) continue;
        final double prob = exp(frame.topKLogProbs[k]).clamp(0.0, 1.0);
        if (prob < minKeepProb) continue;
        final double prev = result[name] ?? 0.0;
        if (prob > prev) result[name] = prob;
      }
    }
    return result;
  }

  /// Convenience stream transformer converting a live `TajweedSession.chunks` stream
  /// into decoded [TranscriptionResult]s for model-output-only consumers or custom pipelines.
  static Stream<TranscriptionResult> decodeSessionStream(
    TajweedSession session, {
    required TajweedTokens vocab,
    bool requireQalqalahHead = true,
    double minKeepProb = defaultMinKeepProb,
    int streamEpoch = 0,
  }) {
    final decoder = TajweedTakeDecoder(
      vocab: vocab,
      requireQalqalahHead: requireQalqalahHead,
      minKeepProb: minKeepProb,
    );
    return session.chunks.map(
      (chunk) => decoder.decodeChunk(chunk, streamEpoch: streamEpoch),
    );
  }
}
