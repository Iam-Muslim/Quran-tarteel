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

/// A letter the model heard in the frames [first] to [last]. [isSure]: the model
/// did not waver between letters.
typedef _HeardLetter = ({int id, int first, int last, double prob, bool isSure});

/// Stateless/per-take extractor that converts [TajweedChunk] and [TajweedHeads]
/// outputs from `quranlab_tajweedformer` into [TranscriptionResult]s without owning
/// client/model lifecycles or swallowing SDK errors.
class TajweedTakeDecoder {
  static const int defaultTopK = 8;
  static const double defaultMinKeepProb = 0.005;

  /// The least probability of a letter in [TokenNeuralAcoustics.faintBefore].
  static const double minFaintProb = 0.20;

  /// How long before a token its faint letters may be, so that stray sounds of a
  /// long pause are not taken for letters.
  static const int maxFaintMs = 800;

  /// [TokenNeuralAcoustics.whisperedBefore]: the least probability of a letter,
  /// how many there must be, and how close after each other.
  static const double minWhisperProb = 0.03;
  static const int minWhisperRun = 3;
  static const int maxWhisperGapMs = 400;

  /// The least share a letter that was not written must have among all letters.
  /// In a weak voice the model knows which letter it hears; in noise it wavers.
  static const double minLetterShare = 0.70;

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
  final List<
      ({
        String name,
        int firstMs,
        int lastMs,
        Map<String, double> probs,
      })> _altProbs = [];

  /// The likeliest letters in order, written or not, with their frames.
  final List<_HeardLetter> _heard = [];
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
    _heard.clear();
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

    // A letter that goes on into the new frames is read again from its start.
    int start = firstFrame;
    while (_heard.isNotEmpty && _heard.last.last >= firstFrame) {
      start = min(start, _heard.removeLast().first);
    }
    for (int f = start; f < decoded.frames.length; f++) {
      final frame = decoded.frames[f];
      int id = -1;
      double prob = 0.0;
      double letters = 1.0;
      for (int k = 0; k < frame.topK.length; k++) {
        final double p = exp(frame.topKLogProbs[k]);
        if (frame.topK[k] == vocab.blank ||
            frame.topK[k] == vocab.wordBar ||
            PhoneticSymbols.isControlToken(vocab.name(frame.topK[k]))) {
          letters -= p;
        } else if (p > prob) {
          id = frame.topK[k];
          prob = p;
        }
      }
      if (prob < minWhisperProb) continue;
      _HeardLetter letter = (
        id: id,
        first: f,
        last: f,
        prob: prob,
        isSure: prob >= minLetterShare * letters,
      );
      if (_heard.isNotEmpty && _heard.last.id == id && f - _heard.last.last <= 3) {
        final before = _heard.removeLast();
        letter = (
          id: id,
          first: before.first,
          last: f,
          prob: max(before.prob, prob),
          isSure: before.prob > prob ? before.isSure : letter.isSure,
        );
      }
      _heard.add(letter);
    }
    int next = 0; // in _heard
    int lastFrame = -1; // of the token before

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

      // The letters between the token before and this one.
      final unwritten = <_HeardLetter>[];
      final whispered = <_HeardLetter>[];
      int run = 0;
      for (; next < _heard.length; next++) {
        final letter = _heard[next];
        if (letter.last * baseFrameMs >= token.firstMs) break;
        if (letter.first <= lastFrame) continue;
        final bool isClose = unwritten.isNotEmpty &&
            (letter.first - unwritten.last.last) * baseFrameMs <=
                maxWhisperGapMs;
        run = !letter.isSure ? 0 : isClose ? run + 1 : 1;
        unwritten.add(letter);
        if (run == minWhisperRun) {
          whispered.addAll(unwritten.skip(unwritten.length - run));
        } else if (run > minWhisperRun) {
          whispered.add(letter);
        }
      }
      lastFrame = token.lastMs ~/ baseFrameMs;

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
          faintBefore: {
            if (whispered.isEmpty)
              for (final letter in unwritten)
                if (letter.prob >= minFaintProb &&
                    letter.id != token.id &&
                    letter.last * baseFrameMs >= token.firstMs - maxFaintMs)
                  vocab.name(letter.id): letter.prob,
          },
          whisperedBefore: [
            for (final letter in whispered)
              (
                token: vocab.name(letter.id),
                start: letter.first * baseFrameMs / 1000.0 - timestamps.last,
                end: (letter.last + 1) * baseFrameMs / 1000.0 - timestamps.last,
              ),
          ],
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

  /// Extracts `P(burst)`: the mean of `attr_qalqalah[:,1] + attr_qalqalah[:,2]`
  /// over the loudest `240 ms` window that starts from `0` to `240 ms` after the
  /// token's spike (the burst follows the spike at no fixed distance).
  /// Gapped or incomplete frames return `score: null` and `isComplete: false`.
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
    final int windowFrames = max(1, 240 ~/ frameMs);
    final int start = tokenIndex >= 0 && tokenIndex < tokens.length
        ? tokens[tokenIndex].lastMs ~/ frameMs
        : frameProbs.length;
    final int targetEnd = start + 2 * windowFrames;

    double sum = 0.0;
    double best = 0.0;
    int covered = 0;
    bool hasGap = false;
    for (int f = start; f < min(frameProbs.length, targetEnd); f++) {
      if (f >= frameCovered.length || !frameCovered[f]) {
        hasGap = true;
        continue;
      }
      covered++;
      sum += frameProbs[f];
      if (f >= start + windowFrames) sum -= frameProbs[f - windowFrames];
      best = max(best, sum);
    }
    final bool isComplete = covered == targetEnd - start;
    return (
      score: isComplete ? best / windowFrames : null,
      coveredFrames: covered,
      expectedFrames: targetEnd - start,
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
    if (frames.isEmpty) return {};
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
