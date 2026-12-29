import 'dart:async';

import '../models/transfer_task.dart';
import 'transfer_queue_store.dart';

/// Serializes queue state changes so concurrent UI/progress callbacks cannot
/// overwrite newer persisted task snapshots.
class TransferQueueManager {
  static const int maxConcurrentTransfers = 5;

  final TransferQueueStore _store;
  Future<void> _tail = Future<void>.value();

  TransferQueueManager({TransferQueueStore? store})
      : _store = store ?? TransferQueueStore();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  int _comparePending(TransferTask a, TransferTask b) {
    final priorityOrder = a.priority.index.compareTo(b.priority.index);
    if (priorityOrder != 0) return priorityOrder;
    final aUnknown = a.totalBytes <= 0;
    final bUnknown = b.totalBytes <= 0;
    if (aUnknown != bUnknown) return aUnknown ? 1 : -1;
    if (!aUnknown) {
      final sizeOrder = a.totalBytes.compareTo(b.totalBytes);
      if (sizeOrder != 0) return sizeOrder;
    }
    final createdOrder = a.createdAt.compareTo(b.createdAt);
    return createdOrder != 0 ? createdOrder : a.id.compareTo(b.id);
  }

  /// Returns the current queue without changing live task states.
  Future<List<TransferTask>> list() => _serialized(() => _store.load());

  /// Returns the next eligible task: known, smaller files first; unknown sizes
  /// follow known sizes in FIFO order. Active transfers are never preempted.
  Future<TransferTask?> nextQueuedTask({Set<String>? eligibleIds}) => _serialized(() async {
    final tasks = await _store.load();
    final pending = tasks.where((task) =>
      (task.status == TransferStatus.queued ||
       task.status == TransferStatus.retrying) &&
      (eligibleIds == null || eligibleIds.contains(task.id))
    ).toList();
    if (pending.isEmpty) return null;
    pending.sort(_comparePending);
    return pending.first;
  });

  /// Number of active transfers currently persisted in the queue.
  Future<int> runningCount() => _serialized(() async =>
    (await _store.load()).where((task) =>
      task.status == TransferStatus.running
    ).length
  );

  /// Must be called exactly once during application startup, before a transfer
  /// executor starts. A task marked running in persisted storage belongs to a
  /// previous process and is recovered as paused without losing byte progress.
  Future<List<TransferTask>> recoverInterruptedTasks() =>
      _serialized(() async {
        final tasks = await _store.load();
        var changed = false;
        final recovered = tasks.map((task) {
          if (task.status != TransferStatus.running) return task;
          changed = true;
          return task.copyWith(
            status: TransferStatus.paused,
            error: 'Передача прервалась при закрытии приложения. Можно безопасно продолжить после проверки частичного файла.',
          );
        }).toList();
        if (changed) await _store.save(recovered);
        return recovered;
      });

  Future<void> enqueue(TransferTask task) => _serialized(() async {
    if (task.id.trim().isEmpty) throw ArgumentError('У задачи должен быть ID.');
    if (task.totalBytes < 0 || task.transferredBytes < 0 ||
        task.transferredBytes > task.totalBytes) {
      throw ArgumentError('Некорректный размер задачи передачи.');
    }
    if (task.status != TransferStatus.queued) {
      throw ArgumentError('Новая задача должна иметь статус «в очереди».');
    }
    final tasks = await _store.load();
    if (tasks.any((item) => item.id == task.id)) {
      throw StateError('Задача с таким ID уже существует.');
    }
    await _store.save([...tasks, task]);
  });

  /// Marks eligible queued tasks that have exhausted their retry budget
  /// as failed and returns their updated snapshots for dispatcher completion.
  Future<List<TransferTask>> failExhaustedQueuedTasks({
    required Set<String> eligibleIds,
  }) => _serialized(() async {
    final tasks = await _store.load();
    final failed = <TransferTask>[];
    var changed = false;
    for (var index = 0; index < tasks.length; index++) {
      final task = tasks[index];
      if (!eligibleIds.contains(task.id) ||
          (task.status != TransferStatus.queued &&
           task.status != TransferStatus.retrying) ||
          task.attempts < task.maxAttempts) {
        continue;
      }
      final updated = task.copyWith(
        status: TransferStatus.failed,
        error: 'Исчерпано число попыток передачи.',
      );
      tasks[index] = updated;
      failed.add(updated);
      changed = true;
    }
    if (changed) await _store.save(tasks);
    return failed;
  });

  /// Atomically starts the highest-priority task among those that currently
  /// have registered executors. Unregistered queued tasks cannot block the
  /// dispatcher, and selection plus state transition happen in one serialized
  /// operation to avoid a race between nextQueuedTask() and markRunning().
  Future<TransferTask?> markNextRunning({required Set<String> eligibleIds}) =>
      _serialized(() async {
        final tasks = await _store.load();
        final running = tasks.where((item) =>
          item.status == TransferStatus.running
        ).length;
        if (running >= maxConcurrentTransfers) return null;

        final pending = tasks.where((item) =>
          (item.status == TransferStatus.queued ||
           item.status == TransferStatus.retrying) &&
          eligibleIds.contains(item.id) &&
          item.attempts < item.maxAttempts
        ).toList()..sort(_comparePending);
        if (pending.isEmpty) return null;

        final task = pending.first;
        final updated = task.copyWith(
          status: TransferStatus.running,
          attempts: task.attempts + 1,
          clearError: true,
        );
        final index = tasks.indexWhere((item) => item.id == task.id);
        tasks[index] = updated;
        await _store.save(tasks);
        return updated;
      });

  Future<TransferTask> markRunning(String id) => _serialized(() async {
    final task = await _require(id);
    final tasks = await _store.load();
    final running = tasks.where((item) =>
      item.status == TransferStatus.running
    ).length;
    if (running >= maxConcurrentTransfers) {
      throw StateError('Достигнут лимит: одновременно можно передавать не более пяти задач.');
    }
    final pending = tasks.where((item) =>
      item.status == TransferStatus.queued ||
      item.status == TransferStatus.retrying
    ).toList()..sort(_comparePending);
    if (pending.isNotEmpty && pending.first.id != id) {
      throw StateError('Сначала должна запускаться задача с меньшим размером файла.');
    }
    if (task.status != TransferStatus.queued &&
        task.status != TransferStatus.retrying) {
      throw StateError('Эту задачу нельзя запустить из текущего состояния.');
    }
    if (task.attempts >= task.maxAttempts) {
      throw StateError('Исчерпано число попыток передачи.');
    }
    final updated = task.copyWith(
      status: TransferStatus.running,
      attempts: task.attempts + 1,
      clearError: true,
    );
    await _replace(updated);
    return updated;
  });

  Future<TransferTask> updateProgress(String id, int transferredBytes) =>
      _serialized(() async {
        final task = await _require(id);
        if (task.status != TransferStatus.running) {
          throw StateError('Прогресс можно обновлять только у активной задачи.');
        }
        if (transferredBytes < 0) {
          throw ArgumentError('Получен отрицательный объём передачи.');
        }
        // A zero total means the remote size is unknown, not that the file is empty.
        // Preserve the measured byte count while keeping the UI progress indeterminate.
        final bounded = task.totalBytes == 0
            ? transferredBytes
            : transferredBytes.clamp(0, task.totalBytes).toInt();
        final updated = task.copyWith(transferredBytes: bounded);
        await _replace(updated);
        return updated;
      });

  Future<TransferTask> pause(String id) => _serialized(() async {
    final task = await _require(id);
    // A persisted status change cannot stop an executor that is already
    // performing network I/O. Running tasks must be stopped cooperatively by
    // the dispatcher before they can safely become paused.
    if (task.status != TransferStatus.queued &&
        task.status != TransferStatus.retrying) {
      throw StateError(
        'Активную передачу нельзя приостановить напрямую: сначала её должен безопасно остановить исполнитель.',
      );
    }
    final updated = task.copyWith(status: TransferStatus.paused);
    await _replace(updated);
    return updated;
  });

  /// Marks a task paused only after its executor has stopped safely.
  Future<TransferTask> markPausedAfterExecutorStopped(String id) =>
      _serialized(() async {
        final task = await _require(id);
        if (task.status != TransferStatus.running) {
          throw StateError('Приостановить можно только активную задачу.');
        }
        final updated = task.copyWith(
          status: TransferStatus.paused,
          error: 'Передача приостановлена пользователем. Прогресс сохранён.',
        );
        await _replace(updated);
        return updated;
      });

  Future<TransferTask> complete(String id) => _serialized(() async {
    final task = await _require(id);
    if (task.status != TransferStatus.running) {
      throw StateError('Завершить можно только активную задачу.');
    }
    final updated = task.copyWith(
      status: TransferStatus.completed,
      transferredBytes: task.totalBytes == 0
          ? task.transferredBytes
          : task.totalBytes,
      completedAt: DateTime.now(),
      clearError: true,
    );
    await _replace(updated);
    return updated;
  });

  Future<TransferTask> fail(String id, String reason) =>
      _serialized(() async {
        final task = await _require(id);
        if (task.status != TransferStatus.running) {
          throw StateError('Ошибка может быть записана только для активной задачи.');
        }
        final canRetry = task.attempts < task.maxAttempts;
        final updated = task.copyWith(
          status: canRetry ? TransferStatus.retrying : TransferStatus.failed,
          error: reason,
        );
        await _replace(updated);
        return updated;
      });

  /// Re-queues a paused/failed job while preserving its verified byte progress.
  /// The transfer executor must validate the saved partial data before appending;
  /// the persisted counter alone is never proof that the partial file is valid.
  Future<TransferTask> retry(String id) => _serialized(() async {
    final task = await _require(id);
    if (task.status != TransferStatus.paused &&
        task.status != TransferStatus.failed) {
      throw StateError('Повторить можно только приостановленную или неудачную задачу.');
    }
    final updated = task.copyWith(
      status: TransferStatus.queued,
      attempts: 0,
      clearError: true,
      clearCompletedAt: true,
    );
    await _replace(updated);
    return updated;
  });

  /// Backward-compatible alias. Despite the historical name, progress is kept.
  @Deprecated('Use retry(); this method no longer resets transfer progress.')
  Future<TransferTask> retryFromStart(String id) => retry(id);

  Future<void> remove(String id) => _serialized(() async {
    final tasks = await _store.load();
    final index = tasks.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final task = tasks[index];
    if (task.status == TransferStatus.running) {
      throw StateError('Нельзя удалить задачу во время передачи.');
    }
    await _store.remove(id);
  });

  Future<TransferTask> _require(String id) async {
    final tasks = await _store.load();
    for (final task in tasks) {
      if (task.id == id) return task;
    }
    throw StateError('Задача передачи не найдена.');
  }

  Future<void> _replace(TransferTask updated) async {
    final tasks = await _store.load();
    final index = tasks.indexWhere((task) => task.id == updated.id);
    if (index < 0) throw StateError('Задача передачи не найдена.');
    tasks[index] = updated;
    await _store.save(tasks);
  }
}
