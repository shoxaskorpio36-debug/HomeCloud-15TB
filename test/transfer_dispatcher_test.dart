import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/transfer_task.dart';
import 'package:homecloud15tb/services/transfer_dispatcher.dart';
import 'package:homecloud15tb/services/transfer_queue_manager.dart';
import 'package:homecloud15tb/services/transfer_queue_store.dart';

class _MemoryStore extends TransferQueueStore {
  List<TransferTask> tasks = [];
  bool failNextSave = false;

  @override
  Future<List<TransferTask>> load() async => List<TransferTask>.from(tasks);

  @override
  Future<void> save(List<TransferTask> value) async {
    if (failNextSave) {
      failNextSave = false;
      throw StateError('simulated queue storage failure');
    }
    tasks = List<TransferTask>.from(value);
  }

  @override
  Future<void> remove(String id) async {
    tasks.removeWhere((task) => task.id == id);
  }

}

TransferTask _task(
  String id, {
  int size = 100,
  TransferPriority priority = TransferPriority.manual,
}) {
  final now = DateTime.utc(2026, 12, 29);
  return TransferTask(
    id: id,
    profileId: 'nas',
    sourcePath: '/phone/$id',
    remotePath: '/backup/$id',
    fileName: id,
    kind: TransferKind.upload,
    priority: priority,
    status: TransferStatus.queued,
    totalBytes: size,
    createdAt: now,
    updatedAt: now,
  );
}

Future<void> _waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition was not reached');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  test('dispatcher never runs more than five executors at once', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    final dispatcher = TransferDispatcher(queue: queue);
    final started = <String>[];
    final gates = List.generate(6, (_) => Completer<void>());
    final futures = <Future<void>>[];

    for (var i = 0; i < 6; i++) {
      final id = 'task-$i';
      futures.add(dispatcher.submit(_task(id), execute: (task, report) async {
        started.add(task.id);
        await gates[i].future;
      }));
    }

    await _waitFor(() => started.length == 5);
    expect(dispatcher.activeExecutors, 5);
    expect(started, hasLength(5));
    expect(started, isNot(contains('task-5')));

    gates[0].complete();
    await _waitFor(() => started.length == 6);
    expect(dispatcher.activeExecutors, 5);

    for (final gate in gates) {
      if (!gate.isCompleted) gate.complete();
    }
    await Future.wait(futures);
    expect((await queue.runningCount()), 0);
  });

  test('manual work is selected before automatic work when a slot opens', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    final dispatcher = TransferDispatcher(queue: queue);
    final started = <String>[];
    final blockers = List.generate(5, (_) => Completer<void>());

    final blockersFutures = <Future<void>>[];
    for (var i = 0; i < 5; i++) {
      blockersFutures.add(dispatcher.submit(
        _task('blocker-$i', priority: TransferPriority.automatic),
        execute: (task, report) async {
          started.add(task.id);
          await blockers[i].future;
        },
      ));
    }
    await _waitFor(() => started.length == 5);

    final automaticGate = Completer<void>();
    final manualGate = Completer<void>();
    final automatic = dispatcher.submit(
      _task('automatic-small', size: 1, priority: TransferPriority.automatic),
      execute: (task, report) async {
        started.add(task.id);
        await automaticGate.future;
      },
    );
    final manual = dispatcher.submit(
      _task('manual-large', size: 9000000, priority: TransferPriority.manual),
      execute: (task, report) async {
        started.add(task.id);
        await manualGate.future;
      },
    );

    blockers.first.complete();
    await _waitFor(() => started.contains('manual-large'));
    expect(started, isNot(contains('automatic-small')));

    blockers.skip(1).forEach((gate) {
      if (!gate.isCompleted) gate.complete();
    });
    await _waitFor(() => started.contains('automatic-small'));

    automaticGate.complete();
    manualGate.complete();
    await Future.wait([...blockersFutures, automatic, manual]);
  });

  test('unregistered queued task cannot block an eligible executor', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    // This smaller task is persisted but has no executor attached yet.
    await queue.enqueue(_task('not-attached-yet', size: 1));
    final dispatcher = TransferDispatcher(queue: queue);
    final started = Completer<void>();

    final transfer = dispatcher.submit(
      _task('registered-task', size: 100),
      execute: (task, report) async => started.complete(),
    );

    await started.future.timeout(const Duration(seconds: 3));
    await transfer;
    final tasks = await queue.list();
    expect(tasks.singleWhere((t) => t.id == 'registered-task').status,
        TransferStatus.completed);
    expect(tasks.singleWhere((t) => t.id == 'not-attached-yet').status,
        TransferStatus.queued);
  });

  test('dispatcher attaches to an existing queued task without duplicating it', () async {
    final store = _MemoryStore();
    final queue = TransferQueueManager(store: store);
    final task = _task('saved-task');
    await queue.enqueue(task);

    final dispatcher = TransferDispatcher(queue: queue);
    final progressSeen = Completer<void>();
    final finishGate = Completer<void>();
    final attached = dispatcher.attach('saved-task', execute: (running, report) async {
      await report(40);
      progressSeen.complete();
      await finishGate.future;
    });

    await progressSeen.future.timeout(const Duration(seconds: 3));
    final inProgress = (await queue.list()).single;
    expect(inProgress.status, TransferStatus.running);
    expect(inProgress.transferredBytes, 40);

    finishGate.complete();
    await attached;
    final completed = (await queue.list()).single;
    expect(completed.status, TransferStatus.completed);
    expect(completed.transferredBytes, 100);
    expect(store.tasks, hasLength(1));
  });

  test('failed executor releases its slot and scheduler continues', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    final dispatcher = TransferDispatcher(queue: queue);
    final secondStarted = Completer<void>();

    final failed = dispatcher.submit(_task('will-fail'), execute: (task, report) async {
      throw StateError('simulated network failure');
    });
    final next = dispatcher.submit(_task('next-task'), execute: (task, report) async {
      secondStarted.complete();
    });

    await expectLater(failed, throwsStateError);
    await secondStarted.future.timeout(const Duration(seconds: 3));
    await next;
    expect((await queue.list()).singleWhere((t) => t.id == 'will-fail').status,
        TransferStatus.retrying);
    expect((await queue.list()).singleWhere((t) => t.id == 'next-task').status,
        TransferStatus.completed);
  });

  test('concurrent attach calls cannot register duplicate executors', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    await queue.enqueue(_task('single-task'));
    final dispatcher = TransferDispatcher(queue: queue);
    final gate = Completer<void>();
    var executions = 0;

    final first = dispatcher.attach('single-task', execute: (task, report) async {
      executions++;
      await gate.future;
    });
    final second = dispatcher.attach('single-task', execute: (task, report) async {
      executions++;
    });

    await expectLater(second, throwsStateError);
    await _waitFor(() => executions == 1);
    gate.complete();
    await first;

    expect(executions, 1);
    expect((await queue.list()).single.status, TransferStatus.completed);
  });
  test('exhausted queued task is failed without blocking the next task', () async {
    final store = _MemoryStore();
    final queue = TransferQueueManager(store: store);
    final exhausted = _task('exhausted').copyWith(attempts: 3);
    await queue.enqueue(exhausted);
    await queue.enqueue(_task('healthy'));
    final dispatcher = TransferDispatcher(queue: queue);
    final started = Completer<void>();

    final exhaustedFuture = dispatcher.attach(
      'exhausted',
      execute: (task, report) async {},
    );
    final healthyFuture = dispatcher.attach(
      'healthy',
      execute: (task, report) async => started.complete(),
    );

    await expectLater(exhaustedFuture, throwsStateError);
    await started.future.timeout(const Duration(seconds: 3));
    await healthyFuture;

    final tasks = await queue.list();
    expect(tasks.singleWhere((task) => task.id == 'exhausted').status,
        TransferStatus.failed);
    expect(tasks.singleWhere((task) => task.id == 'healthy').status,
        TransferStatus.completed);
  });

  test('scheduler storage failure releases unstarted task for safe reattachment', () async {
    final store = _MemoryStore();
    final queue = TransferQueueManager(store: store);
    await queue.enqueue(_task('storage-failure'));
    final dispatcher = TransferDispatcher(queue: queue);
    store.failNextSave = true;

    final attached = dispatcher.attach(
      'storage-failure',
      execute: (task, report) async {},
    );

    await expectLater(attached, throwsStateError);
    expect(dispatcher.activeExecutors, 0);
    expect((await queue.list()).single.status, TransferStatus.queued);
  });


  test('dispatcher can attach to a persisted retrying task and preserve progress', () async {
    final store = _MemoryStore();
    final queued = _task('retrying-saved').copyWith(
      status: TransferStatus.retrying,
      transferredBytes: 40,
      attempts: 1,
    );
    store.tasks = [queued];
    final queue = TransferQueueManager(store: store);
    final dispatcher = TransferDispatcher(queue: queue);
    final attached = dispatcher.attach(
      queued.id,
      execute: (task, report) async {
        expect(task.transferredBytes, 40);
        await report(75);
      },
    );

    await attached;
    final completed = (await queue.list()).single;
    expect(completed.status, TransferStatus.completed);
    expect(completed.transferredBytes, 100);
    expect(completed.attempts, 2);
    expect(store.tasks, hasLength(1));
  });


  test('dispatcher starts smaller waiting transfer first when a slot opens', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    final dispatcher = TransferDispatcher(queue: queue);
    final blockers = List.generate(5, (_) => Completer<void>());
    final started = <String>[];
    final blockerFutures = <Future<void>>[];

    for (var i = 0; i < blockers.length; i++) {
      blockerFutures.add(dispatcher.submit(
        _task('active-$i', size: 100 + i),
        execute: (task, report) async {
          started.add(task.id);
          await blockers[i].future;
        },
      ));
    }
    await _waitFor(() => started.length == 5);

    final largeStarted = Completer<void>();
    final smallStarted = Completer<void>();
    final largeGate = Completer<void>();
    final smallGate = Completer<void>();

    final large = dispatcher.submit(
      _task('waiting-large', size: 9000000),
      execute: (task, report) async {
        started.add(task.id);
        largeStarted.complete();
        await largeGate.future;
      },
    );
    final small = dispatcher.submit(
      _task('waiting-small', size: 100),
      execute: (task, report) async {
        started.add(task.id);
        smallStarted.complete();
        await smallGate.future;
      },
    );

    // A freed slot is assigned to the smallest eligible pending file.
    // The five already-running transfers are not preempted.
    blockers[0].complete();
    await smallStarted.future.timeout(const Duration(seconds: 3));
    expect(started, contains('active-1'));
    expect(started, isNot(contains('waiting-large')));
    expect(dispatcher.activeExecutors, 5);

    blockers[1].complete();
    await largeStarted.future.timeout(const Duration(seconds: 3));

    smallGate.complete();
    largeGate.complete();
    for (final gate in blockers.skip(2)) {
      if (!gate.isCompleted) gate.complete();
    }
    await Future.wait([...blockerFutures, large, small]);
    expect(await queue.runningCount(), 0);
  });


  test('controlled executor pauses after checkpoint, frees slot and resumes progress', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    final dispatcher = TransferDispatcher(queue: queue);
    final started = Completer<void>();
    final allowCheckpoint = Completer<void>();
    var resumeOffset = -1;

    final transfer = dispatcher.submitControlled(
      _task('cooperative'),
      execute: (task, report, control) async {
        if (task.transferredBytes == 0) {
          started.complete();
          await allowCheckpoint.future;
          await report(40);
          control.throwIfPauseRequested();
        } else {
          resumeOffset = task.transferredBytes;
          await report(100);
        }
      },
    );

    await started.future.timeout(const Duration(seconds: 3));
    final pauseFuture = dispatcher.pause('cooperative');
    allowCheckpoint.complete();
    await pauseFuture;
    await transfer;

    final paused = (await queue.list()).single;
    expect(paused.status, TransferStatus.paused);
    expect(paused.transferredBytes, 40);
    expect(dispatcher.activeExecutors, 0);
    expect(await queue.runningCount(), 0);

    final queued = await queue.retry('cooperative');
    expect(queued.transferredBytes, 40);
    await dispatcher.attachControlled(
      'cooperative',
      execute: (task, report, control) async {
        resumeOffset = task.transferredBytes;
        await report(100);
      },
    );
    final completed = (await queue.list()).single;
    expect(resumeOffset, 40);
    expect(completed.status, TransferStatus.completed);
    expect(completed.transferredBytes, 100);
  });

  test('pausing a controlled task starts the next waiting task in the freed slot', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    final dispatcher = TransferDispatcher(queue: queue);
    final firstStarted = Completer<void>();
    final firstCheckpoint = Completer<void>();
    final blockers = List.generate(4, (_) => Completer<void>());
    final blockerStarted = <String>{};
    final blockerFutures = <Future<void>>[];

    final first = dispatcher.submitControlled(
      _task('pause-and-free-slot'),
      execute: (task, report, control) async {
        firstStarted.complete();
        await firstCheckpoint.future;
        await report(25);
        control.throwIfPauseRequested();
      },
    );

    for (var i = 0; i < blockers.length; i++) {
      blockerFutures.add(dispatcher.submit(
        _task('slot-blocker-$i'),
        execute: (task, report) async {
          blockerStarted.add(task.id);
          await blockers[i].future;
        },
      ));
    }

    await firstStarted.future.timeout(const Duration(seconds: 3));
    await _waitFor(() => blockerStarted.length == 4);
    expect(dispatcher.activeExecutors, 5);

    final waitingStarted = Completer<void>();
    final waitingGate = Completer<void>();
    final waiting = dispatcher.submitControlled(
      _task('waiting-after-pause'),
      execute: (task, report, control) async {
        waitingStarted.complete();
        await waitingGate.future;
      },
    );

    final pauseFuture = dispatcher.pause('pause-and-free-slot');
    firstCheckpoint.complete();
    await pauseFuture;
    await waitingStarted.future.timeout(const Duration(seconds: 3));

    final tasks = await queue.list();
    expect(tasks.singleWhere((task) => task.id == 'pause-and-free-slot').status,
        TransferStatus.paused);
    expect(tasks.singleWhere((task) => task.id == 'waiting-after-pause').status,
        TransferStatus.running);
    expect(dispatcher.activeExecutors, 5);

    waitingGate.complete();
    for (final gate in blockers) {
      if (!gate.isCompleted) gate.complete();
    }
    await Future.wait([first, waiting, ...blockerFutures]);
    expect(await queue.runningCount(), 0);
  });

  test('non-cooperative executor is not falsely marked paused on timeout', () async {
    final queue = TransferQueueManager(store: _MemoryStore());
    final dispatcher = TransferDispatcher(queue: queue);
    final started = Completer<void>();
    final gate = Completer<void>();
    final transfer = dispatcher.submitControlled(
      _task('ignores-pause'),
      execute: (task, report, control) async {
        started.complete();
        await gate.future;
      },
    );
    await started.future.timeout(const Duration(seconds: 3));
    await expectLater(
      dispatcher.pause('ignores-pause', timeout: const Duration(milliseconds: 20)),
      throwsA(isA<TimeoutException>()),
    );
    expect((await queue.list()).single.status, TransferStatus.running);
    expect(dispatcher.activeExecutors, 1);
    gate.complete();
    await transfer;
    expect((await queue.list()).single.status, TransferStatus.completed);
  });

}
