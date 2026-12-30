import 'dart:async';

import '../models/transfer_task.dart';
import 'backup_transfer_executor.dart';
import 'transfer_dispatcher.dart';
import 'transfer_queue_manager.dart';

typedef BackupTaskErrorHandler = void Function(
  TransferTask task,
  Object error,
  StackTrace stackTrace,
);

/// Connects persisted automatic-backup jobs to the shared five-slot transfer
/// dispatcher. It never creates or modifies remote directories.
class BackupTransferQueueWorker {
  final TransferQueueManager queue;
  final TransferDispatcher dispatcher;
  final BackupTransferExecutor executor;
  final BackupTaskErrorHandler? onTaskError;
  final Set<String> _attaching = {};

  BackupTransferQueueWorker({
    required this.queue,
    required this.dispatcher,
    required this.executor,
    this.onTaskError,
  });

  /// Call once during app startup, before starting new automatic scans.
  /// Interrupted running jobs are recovered as paused; only queued/retrying
  /// backup jobs are automatically attached and resumed.
  Future<void> start() async {
    await queue.recoverInterruptedTasks();
    await attachPendingBackups();
  }

  /// Attaches all persisted pending backup tasks without waiting for their
  /// network transfers to finish. The dispatcher enforces the global limit
  /// and gives manual transfers priority over automatic backups.
  Future<void> attachPendingBackups() async {
    final tasks = await queue.list();
    for (final task in tasks) {
      if (!_isBackup(task) ||
          (task.status != TransferStatus.queued &&
           task.status != TransferStatus.retrying) ||
          !_attaching.add(task.id)) {
        continue;
      }
      unawaited(_run(task));
    }
  }

  bool _isBackup(TransferTask task) =>
      task.kind == TransferKind.backupPhoto ||
      task.kind == TransferKind.backupVideo ||
      task.kind == TransferKind.backupDocument;

  Future<void> _run(TransferTask task) async {
    try {
      await dispatcher.attach(
        task.id,
        execute: (runningTask, reportProgress) =>
            executor.execute(runningTask, reportProgress),
      );
    } catch (error, stackTrace) {
      // The dispatcher has already persisted the failed/retrying state.
      // Keep the worker alive so one bad file cannot block other backups.
      try {
        onTaskError?.call(task, error, stackTrace);
      } catch (_) {
        // Observability hooks must never escape an unawaited worker task or
        // interfere with scheduling/recovery of the remaining backup jobs.
      }
    } finally {
      _attaching.remove(task.id);
    }
  }
}
