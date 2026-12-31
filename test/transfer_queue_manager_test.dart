import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:homecloud15tb/models/transfer_task.dart';
import 'package:homecloud15tb/services/transfer_queue_manager.dart';
import 'package:homecloud15tb/services/transfer_queue_store.dart';

class _MemoryTransferQueueStore extends TransferQueueStore {
  List<TransferTask> _tasks = [];

  @override
  Future<List<TransferTask>> load() async => List<TransferTask>.from(_tasks);

  @override
  Future<void> save(List<TransferTask> tasks) async {
    _tasks = List<TransferTask>.from(tasks);
  }

  @override
  Future<void> remove(String id) async {
    _tasks.removeWhere((task) => task.id == id);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  TransferTask task({String id = 'task-1', int maxAttempts = 2, int totalBytes = 1000, TransferPriority priority = TransferPriority.manual}) {
    final now = DateTime.utc(2026, 12, 29);
    return TransferTask(
      id: id,
      profileId: 'nas',
      sourcePath: '/phone/file.jpg',
      remotePath: '/Photos/file.jpg',
      fileName: 'file.jpg',
      kind: TransferKind.upload,
      priority: priority,
      status: TransferStatus.queued,
      totalBytes: totalBytes,
      createdAt: now,
      updatedAt: now,
      maxAttempts: maxAttempts,
    );
  }

  test('corrupt persisted queue is reported instead of treated as empty', () async {
    SharedPreferences.setMockInitialValues({
      'home_cloud_transfer_queue_v1': '{invalid-json',
    });
    final store = TransferQueueStore();

    await expectLater(
      store.load(),
      throwsA(isA<StateError>().having(
        (error) => error.message,
        'message',
        contains('исходные данные оставлены без изменений'),
      )),
    );
  });

  test('queue persists a task and rejects duplicate IDs', () async {
    final manager = TransferQueueManager();
    await manager.enqueue(task());
    expect((await manager.list()).single.id, 'task-1');
    await expectLater(manager.enqueue(task()), throwsStateError);
  });

  test('task transitions through running, progress and completed', () async {
    final manager = TransferQueueManager();
    await manager.enqueue(task());
    final running = await manager.markRunning('task-1');
    expect(running.status, TransferStatus.running);
    expect(running.attempts, 1);

    final progress = await manager.updateProgress('task-1', 1400);
    expect(progress.transferredBytes, 1000);
    expect(progress.progress, 1);

    final completed = await manager.complete('task-1');
    expect(completed.status, TransferStatus.completed);
    expect(completed.completedAt, isNotNull);
    expect(completed.isTerminal, isTrue);
  });

  test('failed transfers retry within the configured attempt limit', () async {
    final manager = TransferQueueManager();
    await manager.enqueue(task(maxAttempts: 1));
    await manager.markRunning('task-1');
    final failed = await manager.fail('task-1', 'network unavailable');
    expect(failed.status, TransferStatus.failed);
    expect(failed.error, 'network unavailable');
    await expectLater(manager.markRunning('task-1'), throwsStateError);
  });

  test('running task cannot be paused by changing queue state alone', () async {
    final manager = TransferQueueManager();
    await manager.enqueue(task());
    await manager.markRunning('task-1');
    await manager.updateProgress('task-1', 400);

    await expectLater(manager.pause('task-1'), throwsStateError);
    final stillRunning = (await manager.list()).single;
    expect(stillRunning.status, TransferStatus.running);
    expect(stillRunning.transferredBytes, 400);
  });

  test('retry preserves partial progress and clears the previous error', () async {
    final manager = TransferQueueManager();
    await manager.enqueue(task(maxAttempts: 1));
    await manager.markRunning('task-1');
    await manager.updateProgress('task-1', 400);
    await manager.fail('task-1', 'network unavailable');

    final queued = await manager.retry('task-1');
    expect(queued.status, TransferStatus.queued);
    expect(queued.transferredBytes, 400);
    expect(queued.progress, 0.4);
    expect(queued.attempts, 0);
    expect(queued.error, isNull);

    final resumed = await manager.markRunning('task-1');
    expect(resumed.status, TransferStatus.running);
    expect(resumed.transferredBytes, 400);
  });

  test('queued task can be paused before an executor starts', () async {
    final manager = TransferQueueManager();
    await manager.enqueue(task());

    final paused = await manager.pause('task-1');
    expect(paused.status, TransferStatus.paused);
    expect((await manager.list()).single.status, TransferStatus.paused);
  });


  test('app restart recovers running tasks as paused without losing progress', () async {
    final store = _MemoryTransferQueueStore();
    final firstManager = TransferQueueManager(store: store);
    await firstManager.enqueue(task());
    await firstManager.markRunning('task-1');
    await firstManager.updateProgress('task-1', 400);

    // A new manager instance represents a fresh app process after restart.
    final afterRestart = TransferQueueManager(store: store);
    final recovered = (await afterRestart.recoverInterruptedTasks()).single;
    expect(recovered.status, TransferStatus.paused);
    expect(recovered.transferredBytes, 400);
    expect(recovered.progress, 0.4);
    expect(recovered.error, contains('прервалась'));

    // Recovery is idempotent and does not keep changing the task.
    final secondRead = (await afterRestart.recoverInterruptedTasks()).single;
    expect(secondRead.status, TransferStatus.paused);
    expect(secondRead.transferredBytes, 400);
  });

  test('restart recovery preserves task identity and leaves queued tasks unchanged', () async {
    final store = _MemoryTransferQueueStore();
    final manager = TransferQueueManager(store: store);
    final queued = task(
      id: 'waiting-task',
      totalBytes: 2400,
      priority: TransferPriority.automatic,
    );
    final running = task(
      id: 'interrupted-task',
      totalBytes: 9000,
      priority: TransferPriority.manual,
    );
    await manager.enqueue(queued);
    await manager.enqueue(running);
    await manager.markRunning(running.id);
    await manager.updateProgress(running.id, 3750);

    final beforeQueued = (await manager.list())
        .singleWhere((item) => item.id == queued.id)
        .toJson();
    final recovered = await manager.recoverInterruptedTasks();
    final restored = recovered.singleWhere((item) => item.id == running.id);
    final stillQueued = recovered.singleWhere((item) => item.id == queued.id);

    expect(restored.status, TransferStatus.paused);
    expect(restored.id, running.id);
    expect(restored.profileId, running.profileId);
    expect(restored.sourcePath, running.sourcePath);
    expect(restored.remotePath, running.remotePath);
    expect(restored.fileName, running.fileName);
    expect(restored.kind, running.kind);
    expect(restored.priority, running.priority);
    expect(restored.totalBytes, 9000);
    expect(restored.transferredBytes, 3750);
    expect(restored.attempts, 1);
    expect(restored.maxAttempts, running.maxAttempts);
    expect(restored.createdAt, running.createdAt);
    expect(restored.completedAt, isNull);
    expect(stillQueued.toJson(), beforeQueued);
  });

  test('unknown-size transfers preserve measured bytes through completion', () async {
    final manager = TransferQueueManager();
    final now = DateTime.utc(2026, 12, 29);
    await manager.enqueue(TransferTask(
      id: 'unknown-size',
      profileId: 'nas',
      sourcePath: '/phone/unknown.bin',
      remotePath: '/unknown.bin',
      fileName: 'unknown.bin',
      kind: TransferKind.download,
      status: TransferStatus.queued,
      totalBytes: 0,
      createdAt: now,
      updatedAt: now,
    ));

    await manager.markRunning('unknown-size');
    final progress = await manager.updateProgress('unknown-size', 7340032);
    expect(progress.transferredBytes, 7340032);
    expect(progress.progress, 0);

    final completed = await manager.complete('unknown-size');
    expect(completed.status, TransferStatus.completed);
    expect(completed.transferredBytes, 7340032);
    expect(completed.progress, 1);
  });


  test('five concurrent queue operations preserve every task and progress update', () async {
    final manager = TransferQueueManager(store: _MemoryTransferQueueStore());
    const taskCount = 5;

    await Future.wait(List.generate(
      taskCount,
      (index) => manager.enqueue(task(
        id: 'parallel-$index',
        totalBytes: (index + 1) * 100,
      )),
    ));

    // Launch through the priority selector, never bypassing the scheduler.
    for (var index = 0; index < taskCount; index++) {
      final next = await manager.nextQueuedTask();
      expect(next, isNotNull);
      await manager.markRunning(next!.id);
    }

    await Future.wait(List.generate(
      taskCount,
      (index) => manager.updateProgress(
        'parallel-$index',
        (index + 1) * 50,
      ),
    ));

    final tasks = await manager.list();
    expect(tasks, hasLength(taskCount));
    for (var index = 0; index < taskCount; index++) {
      final current = tasks.singleWhere((item) => item.id == 'parallel-$index');
      expect(current.status, TransferStatus.running);
      expect(current.transferredBytes, (index + 1) * 50);
    }
    expect(await manager.runningCount(), 5);
  });


  test('queue selects smaller known files first and unknown sizes last', () async {
    final manager = TransferQueueManager(store: _MemoryTransferQueueStore());
    await manager.enqueue(task(id: 'large', totalBytes: 9000));
    await manager.enqueue(task(id: 'unknown', totalBytes: 0));
    await manager.enqueue(task(id: 'small', totalBytes: 100));
    await manager.enqueue(task(id: 'medium', totalBytes: 1000));

    expect((await manager.nextQueuedTask())?.id, 'small');
    await manager.markRunning('small');
    expect((await manager.nextQueuedTask())?.id, 'medium');
    await manager.markRunning('medium');
    expect((await manager.nextQueuedTask())?.id, 'large');
    await manager.markRunning('large');
    expect((await manager.nextQueuedTask())?.id, 'unknown');
  });

  test('manager never allows more than five active transfers', () async {
    final manager = TransferQueueManager(store: _MemoryTransferQueueStore());
    for (var index = 1; index <= 6; index++) {
      await manager.enqueue(task(
        id: 'limited-$index',
        totalBytes: index * 100,
      ));
    }

    for (var index = 1; index <= 5; index++) {
      await manager.markRunning('limited-$index');
    }

    expect(await manager.runningCount(), 5);
    await expectLater(
      manager.markRunning('limited-6'),
      throwsStateError,
    );
    expect(await manager.runningCount(), 5);
  });



  test('manual transfers outrank automatic backups regardless of size', () async {
    final manager = TransferQueueManager(store: _MemoryTransferQueueStore());
    await manager.enqueue(task(
      id: 'auto-tiny', totalBytes: 1, priority: TransferPriority.automatic,
    ));
    await manager.enqueue(task(
      id: 'manual-large', totalBytes: 9000000, priority: TransferPriority.manual,
    ));
    await manager.enqueue(task(
      id: 'manual-small', totalBytes: 100, priority: TransferPriority.manual,
    ));

    expect((await manager.nextQueuedTask())?.id, 'manual-small');
    await manager.markRunning('manual-small');
    expect((await manager.nextQueuedTask())?.id, 'manual-large');
    await manager.markRunning('manual-large');
    expect((await manager.nextQueuedTask())?.id, 'auto-tiny');
  });

  test('legacy persisted tasks without priority default to manual', () {
    final now = DateTime.utc(2026, 12, 29);
    final legacy = task().toJson()..remove('priority');
    final restored = TransferTask.fromJson(legacy);
    expect(restored.priority, TransferPriority.manual);
    expect(restored.toJson()['priority'], 'manual');
    expect(now.year, 2026);
  });

  test('running task cannot be removed', () async {
    final manager = TransferQueueManager();
    await manager.enqueue(task());
    await manager.markRunning('task-1');
    await expectLater(manager.remove('task-1'), throwsStateError);
    expect((await manager.list()).single.status, TransferStatus.running);
  });

  test('real persisted queue survives a fresh manager and recovers exact progress', () async {
    SharedPreferences.setMockInitialValues({});
    final firstProcess = TransferQueueManager(store: TransferQueueStore());
    await firstProcess.enqueue(task(id: 'persisted-restart', totalBytes: 2000));
    await firstProcess.markRunning('persisted-restart');
    await firstProcess.updateProgress('persisted-restart', 875);

    // A new store and manager instance read the serialized SharedPreferences data.
    final secondProcess = TransferQueueManager(store: TransferQueueStore());
    final recovered = (await secondProcess.recoverInterruptedTasks()).single;

    expect(recovered.id, 'persisted-restart');
    expect(recovered.status, TransferStatus.paused);
    expect(recovered.totalBytes, 2000);
    expect(recovered.transferredBytes, 875);
    expect(recovered.progress, 0.4375);
    expect(recovered.attempts, 1);
  });

}
