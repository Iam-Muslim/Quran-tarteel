// lib/src/sdk_runner.dart
// Direct, zero-fallback lifecycle and session bridge for quranlab_tajweedformer 4.1+.

import 'dart:async';
import 'dart:typed_data';

import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

import '../scoring.dart';
import 'sdk_bridge.dart';

/// Direct bridge owning [TajweedClient], [TajweedModel], and serialized
/// [TajweedSession] operations across Android, iOS, Windows, Linux, and Web.
///
/// Decodes live chunks and finalized heads via [TajweedTakeDecoder] into
/// [TranscriptionResult]s with zero hardcoded thresholds or silent fallbacks.
class TajweedSdkRunner {
  final String? _apiKey;
  final TajweedClientOptions clientOptions;
  final String? contextProfile;
  final int sampleRate;
  final int topK;
  final double minKeepProb;
  final TajweedSessionBackend backend;
  final int? endOnSilenceMs;
  final bool closeClientOnDispose;

  bool _includeTajweedHeads;

  TajweedClient? _client;
  TajweedModel? _model;
  TajweedSession? _session;
  TajweedSession? _lastSession;
  TajweedTakeDecoder? _decoder;
  StreamSubscription<TajweedChunk>? _chunkSub;
  StreamSubscription<TajweedEvent>? _eventSub;

  Future<TajweedClient>? _clientFuture;
  Future<TajweedModel>? _initFuture;
  Future<void> _sessionOp = Future<void>.value();

  bool _isInitialized = false;
  bool _isDisposed = false;
  int _currentStreamEpoch = 0;
  int _lastFinalEpoch = -1;

  final StreamController<TranscriptionResult> _outputController =
      StreamController<TranscriptionResult>.broadcast();
  final StreamController<TajweedEvent> _eventController =
      StreamController<TajweedEvent>.broadcast();

  TajweedSdkRunner({
    required String apiKey,
    this.clientOptions = const TajweedClientOptions(),
    this.contextProfile,
    this.sampleRate = 16000,
    this.topK = TajweedTakeDecoder.defaultTopK,
    this.minKeepProb = TajweedTakeDecoder.defaultMinKeepProb,
    bool includeTajweedHeads = true,
    this.backend = TajweedSessionBackend.auto,
    this.endOnSilenceMs,
    this.closeClientOnDispose = true,
  })  : _apiKey = apiKey.trim(),
        _includeTajweedHeads = includeTajweedHeads {
    if (_apiKey!.isEmpty) {
      throw const TajweedError(
        TajweedErrorCode.invalidArgument,
        'apiKey must not be empty.',
        fix: 'Pass your QuranLab key (qlk_v1_...) from sdk.quranlab.ai.',
      );
    }
    _validateConfig();
  }

  /// Creates a runner around an existing process-wide [TajweedClient].
  TajweedSdkRunner.fromClient({
    required TajweedClient client,
    this.contextProfile,
    this.sampleRate = 16000,
    this.topK = TajweedTakeDecoder.defaultTopK,
    this.minKeepProb = TajweedTakeDecoder.defaultMinKeepProb,
    bool includeTajweedHeads = true,
    this.backend = TajweedSessionBackend.auto,
    this.endOnSilenceMs,
    this.closeClientOnDispose = false,
  })  : _apiKey = null,
        clientOptions = client.options,
        _client = client,
        _includeTajweedHeads = includeTajweedHeads {
    _validateConfig();
  }

  void _validateConfig() {
    if (sampleRate < 8000 || sampleRate > 48000) {
      throw TajweedError(
        TajweedErrorCode.invalidArgument,
        'sampleRate ($sampleRate) must be between 8000 and 48000 Hz.',
        fix: 'Pass a sample rate in 8000..48000 (16000 recommended).',
      );
    }
    if (topK < 0) {
      throw TajweedError(
        TajweedErrorCode.invalidArgument,
        'topK ($topK) must be >= 0.',
      );
    }
    if (minKeepProb < 0.0 || minKeepProb > 1.0 || minKeepProb.isNaN) {
      throw RangeError.range(minKeepProb, 0, 1, 'minKeepProb');
    }
    if (endOnSilenceMs != null &&
        endOnSilenceMs != 0 &&
        (endOnSilenceMs! < 500 || endOnSilenceMs! > 60000)) {
      throw TajweedError(
        TajweedErrorCode.invalidArgument,
        'endOnSilenceMs ($endOnSilenceMs) must be null, 0, or in 500..60000 ms.',
      );
    }
  }

  bool get isInitialized => _isInitialized;
  bool get isDisposed => _isDisposed;
  bool get includeTajweedHeads => _includeTajweedHeads;
  int get currentStreamEpoch => _currentStreamEpoch;
  TajweedClient? get client => _client;
  TajweedModel? get model => _model;
  TajweedSession? get activeSession => _session;
  TajweedTokens? get tokens => _model?.tokens;
  TajweedSharing? get sharing => _client?.sharing;

  /// Broadcast stream of decoded [TranscriptionResult]s and decoder/SDK errors.
  Stream<TranscriptionResult> get transcriptionStream =>
      _outputController.stream;

  /// Broadcast stream of SDK lifecycle events (`TajweedEnded`, `TajweedBackendChanged`, etc.).
  Stream<TajweedEvent> get eventStream => _eventController.stream;

  /// Heads requested on newly opened sessions (`activeHeads` or `wordOnlyHeads`).
  List<String> get activeSessionHeads => _includeTajweedHeads
      ? TajweedTakeDecoder.activeHeads
      : TajweedTakeDecoder.wordOnlyHeads;

  /// Validated Qalqalah threshold from `model.calibration`, or `null` if unavailable
  /// or not `'validated'` for [contextProfile].
  double? get validatedQalqalahTau {
    final m = _model;
    if (m == null) return null;
    return TajweedTakeDecoder.resolveValidatedQalqalahTau(
      m,
      context: contextProfile,
    );
  }

  /// Resolves the validated Qalqalah threshold or throws [QuranTarteelException]
  /// with [QuranTarteelErrorCode.missingCalibrationThreshold].
  double requireValidatedQalqalahTau() {
    final m = _model;
    if (m == null) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    return TajweedTakeDecoder.requireValidatedQalqalahTau(
      m,
      context: contextProfile,
    );
  }

  void setIncludeTajweedHeads(bool enabled) {
    if (_includeTajweedHeads == enabled) return;
    _includeTajweedHeads = enabled;
    if (_isInitialized) {
      resetBuffer();
    }
  }

  /// Ensures the process-wide [TajweedClient] is created using [apiKey] and [clientOptions].
  Future<TajweedClient> ensureClient() async {
    if (_isDisposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    if (_client != null) return _client!;
    return _clientFuture ??= TajweedClient.create(
      _apiKey!,
      options: clientOptions,
    ).then((c) {
      _client = c;
      return c;
    }).whenComplete(() {
      _clientFuture = null;
    });
  }

  /// Returns whether at least one model build is cached in SDK storage.
  Future<bool> isModelCached() async {
    if (_isDisposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    if (_isInitialized && _model != null) return true;
    final c = await ensureClient();
    final storage = await c.storage();
    return storage.models.isNotEmpty;
  }

  /// Downloads and verifies the model ahead of use without opening the engine.
  Future<void> prefetch({void Function(int done, int total)? onProgress}) async {
    if (_isDisposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    final c = await ensureClient();
    await c.prefetch(onProgress: onProgress);
  }

  /// Opens and warms the [TajweedModel], downloading it on first launch if needed.
  Future<TajweedModel> initialize({
    String? modelVersion,
    void Function(int done, int total)? onDownloadProgress,
  }) {
    if (_isDisposed) {
      return Future.error(
        const QuranTarteelException(QuranTarteelErrorCode.disposed),
      );
    }
    if (_isInitialized && _model != null) return Future.value(_model!);
    if (_initFuture != null) return _initFuture!;
    _initFuture = _doInitialize(
      modelVersion: modelVersion,
      onDownloadProgress: onDownloadProgress,
    );
    return _initFuture!;
  }

  Future<TajweedModel> _doInitialize({
    String? modelVersion,
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    try {
      final c = await ensureClient();
      final m = await c.model(
        version: modelVersion,
        onProgress: onDownloadProgress,
      );
      if (_isDisposed) {
        throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
      }
      _model = m;
      _decoder = TajweedTakeDecoder(
        vocab: m.tokens,
        requireQalqalahHead: _includeTajweedHeads,
        minKeepProb: minKeepProb,
      );
      _isInitialized = true;
      _initFuture = null;
      return m;
    } catch (_) {
      _initFuture = null;
      rethrow;
    }
  }

  /// Builds explicit [TajweedSessionOptions] from runner settings without guessing.
  TajweedSessionOptions buildSessionOptions({TajweedSessionOptions? overrides}) {
    if (overrides != null) return overrides;
    return TajweedSessionOptions(
      context: contextProfile,
      sampleRate: sampleRate,
      heads: activeSessionHeads,
      backend: backend,
      topK: topK,
      endOnSilenceMs: endOnSilenceMs,
    );
  }

  void _emitOutputError(Object error, StackTrace stackTrace) {
    if (!_outputController.isClosed) {
      _outputController.addError(error, stackTrace);
    }
  }

  Future<T> _enqueueSessionOp<T>(
    Future<T> Function() op, {
    bool forwardErrorToStream = false,
  }) {
    final Future<T> next = _sessionOp.then((_) => op(), onError: (_) => op());
    _sessionOp = next.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (forwardErrorToStream) {
          _emitOutputError(error, stackTrace);
        }
      },
    );
    return next;
  }

  TajweedTakeDecoder _resetDecoderForTake() {
    final decoder = TajweedTakeDecoder(
      vocab: _model!.tokens,
      requireQalqalahHead: _includeTajweedHeads,
      minKeepProb: minKeepProb,
    );
    _decoder = decoder;
    return decoder;
  }

  Future<void> _attachSessionStreams(
    TajweedSession session,
    int sessionEpoch,
  ) async {
    await _chunkSub?.cancel();
    _chunkSub = null;
    await _eventSub?.cancel();
    _eventSub = null;

    if (_isDisposed) {
      unawaited(session.cancel().catchError((_) {}));
      return;
    }

    _session = session;
    _lastSession = session;
    final decoder = _resetDecoderForTake();

    _chunkSub = session.chunks.listen(
      (chunk) {
        if (_isDisposed || _outputController.isClosed) return;
        try {
          final result = decoder.decodeChunk(chunk, streamEpoch: sessionEpoch);
          if (result.isFinal) {
            _lastFinalEpoch = sessionEpoch;
          }
          _outputController.add(result);
        } catch (error, stackTrace) {
          _emitOutputError(error, stackTrace);
        }
      },
      onError: _emitOutputError,
    );

    _eventSub = session.events.listen(
      (event) {
        if (_isDisposed) return;
        if (event is TajweedBackendChanged && event.fromChunk == 0) {
          decoder.resetTake();
        } else if (event is TajweedEnded && identical(_session, session)) {
          _session = null;
        }
        if (!_eventController.isClosed) {
          _eventController.add(event);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_eventController.isClosed) {
          _eventController.addError(error, stackTrace);
        }
      },
    );
  }

  Future<void> _openPushSessionLocked({TajweedSessionOptions? options}) async {
    await _closeCurrentSessionLocked(flush: false);
    if (_isDisposed || _model == null) return;

    final int sessionEpoch = _currentStreamEpoch;
    final session = await _model!.session(
      options: buildSessionOptions(overrides: options),
    );
    await _attachSessionStreams(session, sessionEpoch);
  }

  Future<TajweedHeads?> _closeCurrentSessionLocked({
    required bool flush,
    int? flushEpoch,
  }) async {
    final session = _session;
    if (session == null) {
      await _chunkSub?.cancel();
      _chunkSub = null;
      await _eventSub?.cancel();
      _eventSub = null;
      return null;
    }

    if (flush) {
      try {
        final heads = await session.finish();
        if (!_isDisposed &&
            flushEpoch != null &&
            _lastFinalEpoch != flushEpoch &&
            _decoder != null &&
            !_outputController.isClosed) {
          final result = _decoder!.decodeFinishedHeads(
            heads,
            streamEpoch: flushEpoch,
          );
          _lastFinalEpoch = flushEpoch;
          _outputController.add(result);
        }
        return heads;
      } finally {
        if (identical(_session, session)) {
          _session = null;
        }
        await _chunkSub?.cancel();
        _chunkSub = null;
        await _eventSub?.cancel();
        _eventSub = null;
      }
    }

    if (identical(_session, session)) {
      _session = null;
    }
    await _chunkSub?.cancel();
    _chunkSub = null;
    await _eventSub?.cancel();
    _eventSub = null;
    try {
      await session.cancel();
    } on TajweedError catch (e) {
      if (e.code != TajweedErrorCode.sessionClosed &&
          e.code != TajweedErrorCode.cancelled) {
        rethrow;
      }
    }
    return null;
  }

  /// Starts a take using the SDK's built-in microphone (`model.listen()`).
  ///
  /// Supported on Android, iOS, and Web. On Windows and Linux, the C SDK has
  /// no microphone and raises `TajweedError(runtime_unsupported)`.
  Future<void> startListening({TajweedSessionOptions? options}) {
    if (_isDisposed) {
      return Future.error(
        const QuranTarteelException(QuranTarteelErrorCode.disposed),
      );
    }
    if (!_isInitialized || _model == null) {
      return Future.error(
        const QuranTarteelException(QuranTarteelErrorCode.uninitialized),
      );
    }
    _currentStreamEpoch++;
    final int epoch = _currentStreamEpoch;
    return _enqueueSessionOp(() async {
      if (_isDisposed || _model == null || epoch != _currentStreamEpoch) return;
      await _closeCurrentSessionLocked(flush: false);
      if (_isDisposed || _model == null || epoch != _currentStreamEpoch) return;
      final session = await _model!.listen(
        options: buildSessionOptions(overrides: options),
      );
      await _attachSessionStreams(session, epoch);
    });
  }

  /// Starts a take fed by one of `model.sampleClips`.
  Future<void> startClip(TajweedClip clip, {TajweedSessionOptions? options}) {
    if (_isDisposed) {
      return Future.error(
        const QuranTarteelException(QuranTarteelErrorCode.disposed),
      );
    }
    if (!_isInitialized || _model == null) {
      return Future.error(
        const QuranTarteelException(QuranTarteelErrorCode.uninitialized),
      );
    }
    _currentStreamEpoch++;
    final int epoch = _currentStreamEpoch;
    return _enqueueSessionOp(() async {
      if (_isDisposed || _model == null || epoch != _currentStreamEpoch) return;
      await _closeCurrentSessionLocked(flush: false);
      if (_isDisposed || _model == null || epoch != _currentStreamEpoch) return;
      final session = await _model!.listenFrom(
        clip,
        options: buildSessionOptions(overrides: options),
      );
      await _attachSessionStreams(session, epoch);
    });
  }

  /// Starts a take fed by in-memory mono float samples in `[-1.0, 1.0]` at [sampleRate].
  Future<void> startSamples(
    Float32List samples,
    int sampleRate, {
    TajweedSessionOptions? options,
  }) {
    if (_isDisposed) {
      return Future.error(
        const QuranTarteelException(QuranTarteelErrorCode.disposed),
      );
    }
    if (!_isInitialized || _model == null) {
      return Future.error(
        const QuranTarteelException(QuranTarteelErrorCode.uninitialized),
      );
    }
    final copy = Float32List.fromList(samples);
    _currentStreamEpoch++;
    final int epoch = _currentStreamEpoch;
    return _enqueueSessionOp(() async {
      if (_isDisposed || _model == null || epoch != _currentStreamEpoch) return;
      await _closeCurrentSessionLocked(flush: false);
      if (_isDisposed || _model == null || epoch != _currentStreamEpoch) return;
      final session = await _model!.listenFromSamples(
        copy,
        sampleRate,
        options: buildSessionOptions(overrides: options),
      );
      await _attachSessionStreams(session, epoch);
    });
  }

  /// Pushes mono Float32 PCM samples (`[-1.0, 1.0]`) into an active push take,
  /// opening `model.session()` on demand.
  bool pushAudio(Float32List audioChunk, {bool isFinal = false}) {
    if (!_isInitialized || _isDisposed) return false;
    final copy = Float32List.fromList(audioChunk);
    final int pushEpoch = _currentStreamEpoch;

    if (copy.isNotEmpty) {
      _enqueueSessionOp<void>(
        () async {
          if (_isDisposed ||
              !_isInitialized ||
              pushEpoch != _currentStreamEpoch) {
            return;
          }
          if (_session == null) {
            await _openPushSessionLocked();
          }
          final s = _session;
          if (s == null || pushEpoch != _currentStreamEpoch) return;
          await s.push(copy);
        },
        forwardErrorToStream: true,
      );
    }

    if (isFinal) {
      flushThenReset();
    }
    return true;
  }

  /// Alias for [pushAudio].
  bool transcribe(Float32List audioChunk, {bool isFinal = false}) =>
      pushAudio(audioChunk, isFinal: isFinal);

  /// Pushes mono signed 16-bit PCM samples into an active push take.
  bool pushInt16Audio(Int16List audioChunk, {bool isFinal = false}) {
    if (!_isInitialized || _isDisposed) return false;
    final copy = Int16List.fromList(audioChunk);
    final int pushEpoch = _currentStreamEpoch;

    if (copy.isNotEmpty) {
      _enqueueSessionOp<void>(
        () async {
          if (_isDisposed ||
              !_isInitialized ||
              pushEpoch != _currentStreamEpoch) {
            return;
          }
          if (_session == null) {
            await _openPushSessionLocked();
          }
          final s = _session;
          if (s == null || pushEpoch != _currentStreamEpoch) return;
          await s.pushInt16(copy);
        },
        forwardErrorToStream: true,
      );
    }

    if (isFinal) {
      flushThenReset();
    }
    return true;
  }

  /// Cancels any active session and starts a fresh stream epoch.
  void resetBuffer() {
    if (_isDisposed) return;
    _currentStreamEpoch++;
    _decoder?.resetTake();
    if (!_isInitialized) return;
    _enqueueSessionOp<void>(
      () async {
        await _closeCurrentSessionLocked(flush: false);
      },
      forwardErrorToStream: true,
    );
  }

  /// Finishes the current session, emits final decoded heads if needed, and
  /// advances the stream epoch without blocking the caller.
  void flushThenReset() {
    if (_isDisposed) return;
    final int flushEpoch = _currentStreamEpoch;
    _currentStreamEpoch++;
    if (!_isInitialized) return;
    _enqueueSessionOp<void>(
      () async {
        await _closeCurrentSessionLocked(flush: true, flushEpoch: flushEpoch);
      },
      forwardErrorToStream: true,
    );
  }

  /// Finishes the current session and returns its finalized [TajweedHeads].
  Future<TajweedHeads?> finishTake() {
    if (_isDisposed) {
      return Future.error(
        const QuranTarteelException(QuranTarteelErrorCode.disposed),
      );
    }
    final int flushEpoch = _currentStreamEpoch;
    _currentStreamEpoch++;
    if (!_isInitialized) return Future.value(null);
    return _enqueueSessionOp<TajweedHeads?>(
      () => _closeCurrentSessionLocked(flush: true, flushEpoch: flushEpoch),
    );
  }

  /// Reports recited ayahs/outcomes to the active or most recently finished take.
  Future<void> reportRecited({
    required int surah,
    required int ayahFrom,
    required int ayahTo,
    TajweedRecitedOutcome? outcome,
    Map<int, TajweedRecitedOutcome> perAyah = const {},
  }) async {
    if (_isDisposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    await _sessionOp;
    final target = _session ?? _lastSession;
    if (target == null) {
      throw const TajweedError(
        TajweedErrorCode.sessionClosed,
        'No active or recent take is available to report recited ayahs.',
        fix: 'Start or finish a take before calling reportRecited.',
      );
    }
    await target.reportRecited(
      surah: surah,
      ayahFrom: ayahFrom,
      ayahTo: ayahTo,
      outcome: outcome,
      perAyah: perAyah,
    );
  }

  /// Runs `client.diagnose()` on the underlying SDK client.
  Future<TajweedDiagnosis> diagnose() async {
    final c = await ensureClient();
    return c.diagnose();
  }

  /// Connects [transcriptionStream] directly to [scorer.feedTranscript],
  /// dropping stale non-final results from superseded stream epochs.
  StreamSubscription<TranscriptionResult> connectScorer(
    QuranScorer scorer, {
    TajweedSessionErrorCallback? onError,
  }) {
    if (_isDisposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    if (!scorer.isInitialized) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    return transcriptionStream.listen(
      (result) {
        if (!result.isFinal && result.streamEpoch != _currentStreamEpoch) {
          return;
        }
        scorer.feedTranscript(result);
      },
      onError: onError,
    );
  }

  /// Releases the active session, streams, and client (when [closeClientOnDispose] is true).
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _isInitialized = false;

    await _chunkSub?.cancel();
    _chunkSub = null;
    await _eventSub?.cancel();
    _eventSub = null;

    final session = _session;
    _session = null;
    _lastSession = null;
    if (session != null) {
      try {
        await session.cancel();
      } on TajweedError catch (e) {
        if (e.code != TajweedErrorCode.sessionClosed &&
            e.code != TajweedErrorCode.cancelled) {
          rethrow;
        }
      }
    }

    final c = _client;
    _client = null;
    _model = null;
    _decoder = null;
    if (c != null && closeClientOnDispose) {
      await c.close();
    }

    if (!_outputController.isClosed) {
      await _outputController.close();
    }
    if (!_eventController.isClosed) {
      await _eventController.close();
    }
  }

  /// Synchronous disposal trigger for widget `State.dispose()` hooks.
  void destroy() {
    if (_isDisposed) return;
    unawaited(dispose().catchError((_) {}));
  }
}
