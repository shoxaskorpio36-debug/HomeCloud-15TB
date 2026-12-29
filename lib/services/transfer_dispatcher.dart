import 'dart:async';

import '../models/transfer_task.dart';
import 'transfer_queue_manager.dart';
import 'transfer_control.dart';

/// Performs the real I/O for one task. Progress values are absolute byte
/// offsets, not deltas.
typedef TransferExecutor = Future<void> Function(
  TransferTask task,
  Future<void> Function(int transferredBytes) reportProgress,
);

typedef ControlledTransferExecutor = Future<void> Function(
  TransferTask task,
  Future<void> Function(int transferredBytes) reportProgress,
  TransferControl control,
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
  final Map<String, ControlledTransferExecutor> _controlledExecutors = {};
  final Map<String, TransferControl> _controls = {};
  final Map<String, Completer<void>> _completion = {};
  final Set<String> _active = {};
  // Reserve IDs before the first await so concurrent submit/attach calls
  // cannot both register an executor for the same persisted task.
  final Set<String> _registering = {};

  bool _pumping = false;
  bool _pumpAgain = false;

  TransferDispatcher({required this.queue});

  void _claim(String taskId) {
    if (_executors.containsKey(taskId) ||
        _controlledExecutors.containsKey(taskId) ||
        _completion.containsKey(taskId) ||
        !_registering.add(taskId)) {
      throw StateError('Для этой задачи уже зарегистрирован исполнитель.');
    }
  }

  /// Enqueues a task and completes when its executor finishes.
  ///
  /// The task must have a unique ID and queued status. A failed executor is
  /// recorded by the queue and is not immediately retried in a tight loop.
  Future<void> submit(
    TransferTask task, {
    required TransferExecutor execute,
  }) async {
    _claim(task.id);
    try {
      await queue.enqueue(task);
      return await _attachClaimed(task.id, execute: execute);
    } catch (_) {
      _registering.remove(task.id);
      rethrow;
    }
  }

  /// Enqueues a task whose executor supports cooperative safe-point pausing.
  Future<void> submitControlled(TransferTask task, {required ControlledTransferExecutor execute}) async {
    _claim(task.id);
    try {
      await queue.enqueue(task);
      return await _attachClaimed(task.id, controlledExecute: execute);
    } catch (_) {
      _registering.remove(task.id);
      rethrow;
    }
  }

  Future<void> attachControlled(String taskId, {required ControlledTransferExecutor execute}) async {
    _claim(taskId);
    try {
      return await _attachClaimed(taskId, controlledExecute: execute);
    } catch (_) {
      _registering.remove(taskId);
      rethrow;
    }
  }

  /// A timeout never frees a slot while the executor may still be doing I/O.
  Future<void> pause(String taskId, {Duration timeout = const Duration(seconds: 30)}) async {
    if (!_active.contains(taskId)) throw StateError('Для этой задачи нет активного исполнителя.');
    final control = _controls[taskId];
    final completion = _completion[taskId];
    if (control == null || completion == null) throw StateError('Исполнитель не поддерживает безопасную паузу.');
    control.requestPause();
    await completion.future.timeout(timeout, onTimeout: () => throw TimeoutException('Исполнитель ещё не достиг безопасной точки. Передача остаётся активной.'));
  }

  /// Attaches an executor to an already-persisted queued/retrying task.
  ///
  /// This is used when the user resumes a saved transfer: the existing task
  /// and its verified byte offset stay intact instead of creating a duplicate.
  Future<void> attach(
    String taskId, {
    required TransferExecutor execute,
  }) async {
    _claim(taskId);
    try {
      return await _attachClaimed(taskId, execute: execute);
    } catch (_) {
      _registering.remove(taskId);
      rethrow;
    }
  }

  Future<void> _attachClaimed(
    String taskId, {
    TransferExecutor? execute,
    ControlledTransferExecutor? controlledExecute,
  }) async {
    final existing = (await queue.list()).where((task) => task.id == taskId);
    if (existing.isEmpty) {
      throw StateError('Сохранённая задача передачи не найдена.');
    }
    final task = existing.first;
    if (task.status != TransferStatus.queued &&
        task.status != TransferStatus.retrying) {
      throw StateError('Задачу сначала нужно поставить в очередь.');
    }

    final completer = Completer<void>();
    if (execute != null) {
      _executors[taskId] = execute;
    } else if (controlledExecute != null) {
      _controlledExecutors[taskId] = controlledExecute;
    } else {
      throw StateError('Не задан исполнитель передачи.');
    }
    _completion[taskId] = completer;
    _registering.remove(taskId);
    unawaited(_requestPump());
    return completer.future;
  }

  /// Requests a scheduling pass after a task is added or a slot is released.
  Future<void> pump() => _requestPump(propagateErrors: true);

  Future<void> _requestPump({bool propagateErrors = false}) async {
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

          final eligible = <String>{..._executors.keys, ..._controlledExecutors.keys}
              .where((id) => !_active.contains(id)).toSet();
          if (eligible.isEmpty) break;

          // Resolve exhausted tasks explicitly so their returned futures do
          // not remain pending forever while the queue skips them.
          final exhausted = await queue.failExhaustedQueuedTasks(
            eligibleIds: eligible,
          );
          for (final task in exhausted) {
            _executors.remove(task.id);
            _controlledExecutors.remove(task.id);
            final completer = _completion.remove(task.id);
            if (completer != null && !completer.isCompleted) {
              completer.completeError(
                StateError('Исчерпано число попыток передачи.'),
              );
            }
          }
          final runnableIds = eligible
              .where((id) => _executors.containsKey(id) || _controlledExecutors.containsKey(id))
              .toSet();
          if (runnableIds.isEmpty) break;

          // Select and mark in one queue transaction. A higher-priority task
          // without a registered executor must not block eligible work.
          final runningTask = await queue.markNextRunning(
            eligibleIds: runnableIds,
          );
          if (runningTask == null) break;

          final executor = _executors[runningTask.id];
          final controlledExecutor = _controlledExecutors[runningTask.id];
          if (executor == null && controlledExecutor == null) {
            // Defensive recovery: this should be impossible because eligible
            // IDs are derived from the executor registry.
            await queue.pause(runningTask.id);
            continue;
          }

          _active.add(runningTask.id);
          final control = controlledExecutor == null ? null : TransferControl();
          if (control != null) _controls[runningTask.id] = control;
          unawaited(_execute(runningTask, executor, controlledExecutor, control));
        }
      } while (_pumpAgain);
    } catch (error, stackTrace) {
      // A scheduling/storage failure must not leave registered tasks waiting
      // forever. Keep already-running executors untouched; release only tasks
      // that have not started so callers can safely attach them again later.
      final pendingIds = <String>{..._executors.keys, ..._controlledExecutors.keys}
          .where((id) => !_active.contains(id))
          .toList();
      for (final id in pendingIds) {
        _executors.remove(id);
        _controlledExecutors.remove(id);
        final completer = _completion.remove(id);
        if (completer != null && !completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      }
      _pumpAgain = false;
      if (propagateErrors) rethrow;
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
    TransferExecutor? executor,
    ControlledTransferExecutor? controlledExecutor,
    TransferControl? control,
  ) async {
    final completer = _completion[task.id];
    try {
      Future<void> reportProgress(int bytes) => queue.updateProgress(task.id, bytes);
      if (controlledExecutor != null && control != null) {
        await controlledExecutor(task, reportProgress, control);
      } else if (executor != null) {
        await executor(task, reportProgress);
      } else {
        throw StateError('Исполнитель передачи не зарегистрирован.');
      }
      await queue.complete(task.id);
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    } on TransferPauseRequested catch (error, stackTrace) {
      if (control == null || !control.isPauseRequested) {
        try {
          await queue.fail(task.id, error.toString());
        } catch (queueError, queueStack) {
          if (completer != null && !completer.isCompleted) completer.completeError(queueError, queueStack);
          return;
        }
        if (completer != null && !completer.isCompleted) completer.completeError(error, stackTrace);
      } else {
        try {
          await queue.markPausedAfterExecutorStopped(task.id);
          if (completer != null && !completer.isCompleted) completer.complete();
        } catch (queueError, queueStack) {
          if (completer != null && !completer.isCompleted) completer.completeError(queueError, queueStack);
        }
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
      _controlledExecutors.remove(task.id);
      _controls.remove(task.id);
      _completion.remove(task.id);
      unawaited(_requestPump());
    }
  }

  /// Number of executor callbacks currently running in this dispatcher.
  int get activeExecutors => _active.length;
}
