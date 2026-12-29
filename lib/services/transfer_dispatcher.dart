import 'dart:async';

import '../models/transfer_task.dart';
import 'transfer_queue_manager.dart';

/// Performs the real I/O for one task. Progress values are absolute byte
/// offsets, not deltas.
typedef TransferExecutor = Future<void> Function(
  TransferTask task,
  Future<void> Function(int transferredBytes) reportProgress,
);

/// Central in-process scheduler shared by uploads, downloads and backups.
///
/// It starts at most five executors, always selects the highest-priority
/// eligible task, and never cancels an executor that has already started.
class TransferDispatcher {
  static const int maxConcurrentTransfers =
      TransferQueueManager.maxConcurrentTransfers;

  final TransferQueueManager queue;

  final Map<String, TransferExecutor> _executors = {};
  final Map<String, Completer<void>> _completion = {};
  final Set<String> _active = {};

  bool _pumping = false;
  bool _pumpAgain = false;

  TransferDispatcher({required this.queue});

  /// Enqueues a task and completes when its executor finishes.
  ///
  /// The task must have a unique ID and queued status. A failed executor is
  /// recorded by the queue and is not immediately retried in a tight loop.
  Future<void> submit(
    TransferTask task, {
    required TransferExecutor execute,
  }) async {
    if (_executors.containsKey(task.id) || _completion.containsKey(task.id)) {
      throw StateError('Для этой задачи уже зарегистрирован исполнитель.');
    }

    final completer = Completer<void>();
    _executors[task.id] = execute;
    _completion[task.id] = completer;

    try {
      await queue.enqueue(task);
    } catch (_) {
      _executors.remove(task.id);
      _completion.remove(task.id);
      rethrow;
    }

    _requestPump();
    return completer.future;
  }

  /// Requests a scheduling pass after a task is added or a slot is released.
  Future<void> pump() => _requestPump();

  Future<void> _requestPump() async {
    if (_pumping) {
      _pumpAgain = true;
      return;
    }

    _pumping = true;
    try {
      do {
        _pumpAgain = false;
        while (true) {
          final running = await queue.runningCount();
          if (running >= maxConcurrentTransfers) break;

          final eligible = _executors.keys
              .where((id) => !_active.contains(id))
              .toSet();
          if (eligible.isEmpty) break;

          final next = await queue.nextQueuedTask(eligibleIds: eligible);
          if (next == null) break;

          final executor = _executors[next.id];
          if (executor == null) continue;

          final runningTask = await queue.markRunning(next.id);
          _active.add(next.id);
          unawaited(_execute(runningTask, executor));
        }
      } while (_pumpAgain);
    } finally {
      _pumping = false;
      if (_pumpAgain) {
        _pumpAgain = false;
        unawaited(_requestPump());
      }
    }
  }

  Future<void> _execute(
    TransferTask task,
    TransferExecutor executor,
  ) async {
    final completer = _completion[task.id];
    try {
      await executor(task, (bytes) async {
        await queue.updateProgress(task.id, bytes);
      });
      await queue.complete(task.id);
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    } catch (error, stackTrace) {
      try {
        await queue.fail(task.id, error.toString());
      } catch (queueError, queueStack) {
        if (completer != null && !completer.isCompleted) {
          completer.completeError(queueError, queueStack);
        }
        return;
      }
      if (completer != null && !completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    } finally {
      _active.remove(task.id);
      _executors.remove(task.id);
      _completion.remove(task.id);
      _requestPump();
    }
  }

  /// Number of executor callbacks currently running in this dispatcher.
  int get activeExecutors => _active.length;
}
