import 'dart:async';

/// Cooperative pause signal for a transfer executor.
///
/// Executors must check this signal at safe I/O boundaries. Requesting a pause
/// never interrupts an in-flight write or discards bytes already received.
class TransferControl {
  final Completer<void> _pauseRequested = Completer<void>();

  bool get isPauseRequested => _pauseRequested.isCompleted;
  Future<void> get pauseSignal => _pauseRequested.future;

  void requestPause() {
    if (!_pauseRequested.isCompleted) _pauseRequested.complete();
  }

  /// Throws only after the executor reaches a safe checkpoint.
  void throwIfPauseRequested() {
    if (isPauseRequested) throw const TransferPauseRequested();
  }
}

/// Signals that an executor stopped cleanly at a resumable checkpoint.
class TransferPauseRequested implements Exception {
  const TransferPauseRequested();

  @override
  String toString() => 'Передача приостановлена по запросу пользователя.';
}
