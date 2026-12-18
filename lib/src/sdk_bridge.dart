// lib/src/sdk_bridge.dart
// Direct, zero-fallback bridge from quranlab_tajweedformer SDK outputs to TranscriptionResult.

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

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

  /// Active heads: `log_probs` + `inter1_log_probs` (word matching & fused CTC LLR),
  /// `attr_qalqalah` (Tajweed Qalqalah), and `conf` (per-token confidence).
  static const List<String> activeHeads = <String>[
    'log_probs',
    'inter1_log_probs',
    'attr_qalqalah',
    'conf',
  ];

  /// Minimal heads for word tracking without Tajweed attribute heads.
  static const List<String> wordOnlyHeads = <String>[
    'log_probs',
    'inter1_log_probs',
    'conf',
  ];

  final TajweedTokens vocab;
  final bool requireQalqalahHead;
  final double minKeepProb;

  final List<double> _qalqalahFrameProbs = [];
  final List<double> _logProbs = [];
  final List<double> _inter1LogProbs = [];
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

  /// Resolves the typed [CalibrationProfile] from [calibration] for [context]
  /// (or `calibration.defaultContext`), or returns `null`.
  static CalibrationProfile? resolveCalibrationProfileFromCalibration(
    TajweedCalibration calibration, {
    String? context,
    int? chunkMs,
  }) {
    final String? ctx = (context != null && context.isNotEmpty)
        ? context
        : calibration.defaultContext;
    return CalibrationProfile.tryParseJson(
      calibration.json,
      context: ctx,
      chunkMs: chunkMs,
    );
  }

  /// Resolves the full calibrated [CalibrationProfile] from `model.calibration`
  /// using `model.chunkMs()` directly, or returns `null`.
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
    final int chunkMs = model.chunkMs(ctx);
    return resolveCalibrationProfileFromCalibration(
      cal,
      context: ctx,
      chunkMs: chunkMs > 0 ? chunkMs : null,
    );
  }

  /// Resolves the Qalqalah threshold from [calibration] for [context] and
  /// optional [preset], reading `contexts.<ctx>.qalqalah.{preset_tau,tau}`
  /// (used in TajweedFormer V4 4.0.0 and 4.1.x `calibration.json`) with
  /// fallback to `contexts.<ctx>.sites.qalqalah.{thresholds,preset_tau,tau}`,
  /// or returns `null` when unavailable.
  static double? resolveQalqalahTauFromCalibration(
    TajweedCalibration calibration, {
    required String context,
    String? preset,
  }) {
    if (context.isEmpty) return null;
    final String? resolvedPreset = preset ?? calibration.defaultPreset;

    double? readQalqalahBlock(List<String> basePath) {
      if (resolvedPreset != null) {
        final Object? presetTau = calibration.value(<String>[
          ...basePath,
          'preset_tau',
          resolvedPreset,
        ]);
        if (presetTau is num) return presetTau.toDouble();

        final Object? threshTau = calibration.value(<String>[
          ...basePath,
          'thresholds',
          resolvedPreset,
        ]);
        if (threshTau is num) return threshTau.toDouble();
      }

      final bool hasPresetMap =
          calibration.value(<String>[...basePath, 'preset_tau']) is Map ||
          calibration.value(<String>[...basePath, 'thresholds']) is Map;
      if (preset != null && hasPresetMap) {
        return null;
      }

      final Object? directTau = calibration.value(<String>[...basePath, 'tau']);
      return directTau is num ? directTau.toDouble() : null;
    }

    final Object? directBlock =
        calibration.value(<String>['contexts', context, 'qalqalah']);
    if (directBlock is Map) {
      return readQalqalahBlock(<String>['contexts', context, 'qalqalah']);
    }

    if (resolvedPreset != null) {
      final double? standard = calibration.threshold(
        context,
        'qalqalah',
        resolvedPreset,
      );
      if (standard != null) return standard;
    }

    return readQalqalahBlock(
      <String>['contexts', context, 'sites', 'qalqalah'],
    );
  }

  /// Resolves the Qalqalah threshold from `model.calibration`, or returns
  /// `null` when unavailable for the target context/preset.
  static double? resolveValidatedQalqalahTau(
    TajweedModel model, {
    String? context,
    String? preset,
  }) {
    final cal = model.calibration;
    if (cal == null) return null;
    final String? ctx = (context != null && context.isNotEmpty)
        ? context
        : (model.defaultContext.isNotEmpty
            ? model.defaultContext
            : cal.defaultContext);
    if (ctx == null || ctx.isEmpty) return null;
    return resolveQalqalahTauFromCalibration(
      cal,
      context: ctx,
      preset: preset,
    );
  }

  /// Clears per-take frame caches (e.g. before a new take or backend reset).
  void resetTake() {
    _qalqalahFrameProbs.clear();
    _logProbs.clear();
    _inter1LogProbs.clear();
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
        _logProbs.clear();
        _inter1LogProbs.clear();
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
          }
          final int trimBaseElems = chunk.firstFrame * vocab.count;
          if (_logProbs.length > trimBaseElems) {
            _logProbs.removeRange(trimBaseElems, _logProbs.length);
          }
          if (_inter1LogProbs.length > trimBaseElems) {
            _inter1LogProbs.removeRange(trimBaseElems, _inter1LogProbs.length);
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
      endMs: chunk.endMs,
      firstFrame: chunk.firstFrame,
      streamEpoch: streamEpoch,
      capHeadWindow: true,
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
      endMs: decoded.frames.length * logProbsHead.frameMs,
      firstFrame: 0,
      streamEpoch: streamEpoch,
      capHeadWindow: false,
    );
  }

  TranscriptionResult _decode({
    required TajweedDecoded decoded,
    required TajweedHeads heads,
    required int startMs,
    required int endMs,
    required int firstFrame,
    required int streamEpoch,
    required bool capHeadWindow,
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
      }
      for (int f = 0; f < qalqalahHead.frames; f++) {
        _qalqalahFrameProbs[chunkOffset + f] =
            qalqalahHead.at(f, 1) + qalqalahHead.at(f, 2);
      }
      if (_qalqalahFrameProbs.length > needed) {
        _qalqalahFrameProbs.removeRange(needed, _qalqalahFrameProbs.length);
      }
    }

    _appendCtcMatrixHead(
      head: logProbsHead,
      dst: _logProbs,
      firstFrame: firstFrame,
      baseFrameMs: baseFrameMs,
      mergeWordBarToBlank: false,
    );

    final TajweedHead? inter1Head = heads['inter1_log_probs'];
    if (inter1Head != null) {
      _appendCtcMatrixHead(
        head: inter1Head,
        dst: _inter1LogProbs,
        firstFrame: firstFrame,
        baseFrameMs: baseFrameMs,
        mergeWordBarToBlank: true,
      );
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

      final double qalScore =
          (qalqalahHead != null && _qalqalahFrameProbs.isNotEmpty)
              ? extractTokenQalqalahScore(
                  tokenIndex: i,
                  tokens: decoded.tokens,
                  frameProbs: _qalqalahFrameProbs,
                  frameMs: qalqalahHead.frameMs,
                  baseFrameMs: baseFrameMs,
                )
              : 0.0;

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

      final int peakFrame = decoded.frames.isNotEmpty
          ? (token.peakMs ~/ baseFrameMs).clamp(0, decoded.frames.length - 1)
          : -1;
      final double? peakTopLogProb =
          peakFrame >= 0 ? decoded.frames[peakFrame].topLogProb : null;

      tokenStrings.add(token.name);
      timestamps.add((token.lastMs + baseFrameMs) / 1000.0);
      tokenDurations.add((token.lastMs + baseFrameMs - token.firstMs) / 1000.0);
      tokenAcoustics.add(
        TokenNeuralAcoustics(
          qalqalahScore: qalScore,
          confScore: token.confidence,
          topLogProb: peakTopLogProb,
          altProbs: altProbs,
        ),
      );
    }
    if (_altProbs.length > count) {
      _altProbs.removeRange(count, _altProbs.length);
    }

    final int vocabCount = vocab.count;
    final int baseFrames = vocabCount > 0 ? _logProbs.length ~/ vocabCount : 0;
    final AcousticHeadWindow? headWindow = baseFrames > 0
        ? _buildHeadWindow(
            baseFrames: baseFrames,
            baseFrameMs: baseFrameMs,
            vocabCount: vocabCount,
            capHeadWindow: capHeadWindow,
          )
        : null;

    return TranscriptionResult(
      text: tokenStrings.join(''),
      isFinal: decoded.isFinal,
      startTime: startMs,
      tokens: tokenStrings,
      timestamps: timestamps,
      durations: tokenDurations,
      neuralAcoustics: tokenAcoustics,
      headWindow: headWindow,
      streamEpoch: streamEpoch,
      audioElapsedSeconds: endMs / 1000.0,
    );
  }

  AcousticHeadWindow _buildHeadWindow({
    required int baseFrames,
    required int baseFrameMs,
    required int vocabCount,
    required bool capHeadWindow,
  }) {
    const int maxStreamingWindowMs = 20000;
    final int maxFrames = max(1, maxStreamingWindowMs ~/ baseFrameMs);
    final int winFirstFrame =
        (capHeadWindow && baseFrames > maxFrames) ? baseFrames - maxFrames : 0;
    final int winFrameCount = baseFrames - winFirstFrame;
    final int startElem = winFirstFrame * vocabCount;
    final int elemCount = winFrameCount * vocabCount;

    final Float32List logSlice = Float32List(elemCount);
    for (int i = 0; i < elemCount; i++) {
      logSlice[i] = _logProbs[startElem + i];
    }

    Float32List? inter1Slice;
    if (_inter1LogProbs.length == _logProbs.length) {
      inter1Slice = Float32List(elemCount);
      for (int i = 0; i < elemCount; i++) {
        inter1Slice[i] = _inter1LogProbs[startElem + i];
      }
    }

    return AcousticHeadWindow(
      frameMs: baseFrameMs,
      firstFrame: winFirstFrame,
      frameCount: winFrameCount,
      vocabCount: vocabCount,
      blankId: vocab.blank,
      wordBarId: vocab.wordBar,
      vocabNames: vocab.names,
      logProbs: logSlice,
      inter1LogProbs: inter1Slice,
    );
  }

  void _appendCtcMatrixHead({
    required TajweedHead head,
    required List<double> dst,
    required int firstFrame,
    required int baseFrameMs,
    required bool mergeWordBarToBlank,
  }) {
    if (head.frames <= 0 || head.frameMs <= 0) return;
    final int classes = head.classes;
    final int vocabCount = vocab.count;
    if (classes < vocabCount || vocabCount <= 0) return;

    final int chunkOffsetFrames = (firstFrame * baseFrameMs) ~/ head.frameMs;
    final int needed = (chunkOffsetFrames + head.frames) * vocabCount;
    while (dst.length < needed) {
      dst.add(double.negativeInfinity);
    }

    final int? wordBarId = vocab.wordBar;
    final int blankId = vocab.blank;
    final vals = head.values;
    for (int f = 0; f < head.frames; f++) {
      final int srcBase = f * classes;
      final int dstBase = (chunkOffsetFrames + f) * vocabCount;
      for (int c = 0; c < vocabCount; c++) {
        dst[dstBase + c] = vals[srcBase + c];
      }
      if (mergeWordBarToBlank &&
          wordBarId != null &&
          wordBarId >= 0 &&
          wordBarId < vocabCount &&
          blankId >= 0 &&
          blankId < vocabCount) {
        final double b = dst[dstBase + blankId];
        final double bar = dst[dstBase + wordBarId];
        dst[dstBase + blankId] = _logAddExp(b, bar);
        dst[dstBase + wordBarId] = double.negativeInfinity;
      }
    }
    if (dst.length > needed) {
      dst.removeRange(needed, dst.length);
    }
  }

  static double _logAddExp(double a, double b) {
    if (a.isNegative && a.isInfinite) return b;
    if (b.isNegative && b.isInfinite) return a;
    if (a >= b) {
      return a + log(1.0 + exp(b - a));
    }
    return b + log(1.0 + exp(a - b));
  }

  /// Formats [TajweedDecoded.tokens] into continuous phonetic text without spaces,
  /// stripping word bars (`|` / [wordBarId]) and CTC control tokens.
  static String formatDecodedText(
    List<TajweedToken> tokens, {
    int? wordBarId,
  }) {
    final buf = StringBuffer();
    for (final token in tokens) {
      final String tok = token.name;
      if ((wordBarId != null && token.id == wordBarId) ||
          PhoneticSymbols.isControlToken(tok)) {
        continue;
      }
      buf.write(tok);
    }
    return buf.toString();
  }

  /// Extracts `P(burst) = mean of attr_qalqalah[:,1] + attr_qalqalah[:,2]` over
  /// the `240 ms` window `[e+2, e+14)` (at 20 ms/frame) following the token's end `e`.
  static double extractTokenQalqalahScore({
    required int tokenIndex,
    required List<TajweedToken> tokens,
    required List<double> frameProbs,
    required int frameMs,
    required int baseFrameMs,
  }) {
    if (frameMs <= 0 || baseFrameMs <= 0) {
      throw QuranTarteelException(
        QuranTarteelErrorCode.missingAcousticHead,
        'Invalid frameMs ($frameMs) or baseFrameMs ($baseFrameMs)',
      );
    }
    if (tokenIndex < 0 || tokenIndex >= tokens.length || frameProbs.isEmpty) {
      return 0.0;
    }
    final TajweedToken token = tokens[tokenIndex];
    final int endFrame = (token.lastMs + baseFrameMs) ~/ frameMs;

    bool hasWordBoundaryAfter = false;
    int nextStartFrame = frameProbs.length;
    for (int j = tokenIndex + 1; j < tokens.length; j++) {
      if (tokens[j].name == '|') {
        hasWordBoundaryAfter = true;
      }
      if (PhoneticSymbols.isControlToken(tokens[j].name)) continue;
      nextStartFrame = tokens[j].firstMs ~/ frameMs;
      break;
    }

    const int qalqalahWindowMs = 240;
    final int windowFrames = max(1, qalqalahWindowMs ~/ frameMs);
    final int winStart = endFrame + 2;
    if (winStart >= frameProbs.length) return 0.0;

    int winEnd = min(frameProbs.length, winStart + windowFrames);
    if (hasWordBoundaryAfter &&
        nextStartFrame >= winStart + (windowFrames ~/ 2)) {
      winEnd = min(winEnd, nextStartFrame);
    }
    if (winEnd <= winStart) return 0.0;

    double sum = 0.0;
    for (int f = winStart; f < winEnd; f++) {
      sum += frameProbs[f];
    }
    return sum / windowFrames;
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
      if (frame.topK.length != frame.topKLogProbs.length) continue;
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
