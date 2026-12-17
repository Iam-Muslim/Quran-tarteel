// lib/src/dictation/worker_transport_io.dart
import 'dart:async';
import 'dart:isolate';

import '../core_types.dart';
import 'sequencer.dart';
import 'worker.dart';

void _alignmentWorkerEntrypoint(SendPort mainSendPort) {
  final commandPort = ReceivePort();
  mainSendPort.send(commandPort.sendPort);

  final sequencer = DictationSequencer(mainSendPort.send);

  commandPort.listen((rawMessage) {
    if (rawMessage is! IsolateCommand) return;

    try {
      if (!sequencer.handleCommand(rawMessage)) {
        Isolate.current.kill();
      }
    } catch (e, stack) {
      mainSendPort.send(IsolateErrorEvent(e, stack));
    }
  });
}

class AlignmentWorkerTransport {
  final void Function(IsolateEvent event) onEvent;

  SendPort? _sendPort;
  Isolate? _isolate;
  ReceivePort? _receivePort;
  Future<void>? _startFuture;
  Completer<void>? _startCompleter;
  bool _isStopped = false;
  final List<IsolateCommand> _pendingCommands = [];

  AlignmentWorkerTransport({required this.onEvent});

  Future<void> start() {
    if (_sendPort != null) return Future.value();
    return _startFuture ??= _startImpl().whenComplete(() {
      _startFuture = null;
    });
  }

  Future<void> _startImpl() async {
    _isStopped = false;
    final receivePort = ReceivePort();
    _receivePort = receivePort;
    final completer = Completer<void>();
    _startCompleter = completer;

    final isolate = await Isolate.spawn(
      _alignmentWorkerEntrypoint,
      receivePort.sendPort,
    );
    if (_isStopped) {
      receivePort.close();
      isolate.kill();
      _startCompleter = null;
      if (!completer.isCompleted) completer.complete();
      return;
    }
    _isolate = isolate;

    receivePort.listen((message) {
      if (_isStopped) return;
      if (message is SendPort) {
        _sendPort = message;
        for (final cmd in _pendingCommands) {
          _sendPort!.send(cmd);
        }
        _pendingCommands.clear();
        if (!completer.isCompleted) completer.complete();
      } else if (message is IsolateEvent) {
        onEvent(message);
      }
    });

    try {
      await completer.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw const QuranTarteelException(
          QuranTarteelErrorCode.isolateStartTimeout,
        ),
      );
    } catch (_) {
      stop();
      rethrow;
    } finally {
      if (identical(_startCompleter, completer)) {
        _startCompleter = null;
      }
    }
  }

  void send(IsolateCommand command) {
    if (_isStopped) return;
    if (_sendPort != null) {
      _sendPort!.send(command);
    } else {
      _pendingCommands.add(command);
    }
  }

  void stop() {
    _isStopped = true;
    if (_startCompleter != null && !_startCompleter!.isCompleted) {
      _startCompleter!.complete();
    }
    _startCompleter = null;
    if (_sendPort != null) {
      _sendPort!.send(const StopIsolateCommand());
    }
    _pendingCommands.clear();
    _receivePort?.close();
    _receivePort = null;
    _isolate?.kill();
    _isolate = null;
    _sendPort = null;
  }
}
