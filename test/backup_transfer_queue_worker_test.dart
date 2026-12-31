import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/backup_manifest_entry.dart';
import 'package:homecloud15tb/models/transfer_task.dart';
import 'package:homecloud15tb/services/backup_manifest_store.dart';
import 'package:homecloud15tb/services/backup_transfer_executor.dart';
import 'package:homecloud15tb/services/backup_transfer_queue_worker.dart';
import 'package:homecloud15tb/services/transfer_dispatcher.dart';
import 'package:homecloud15tb/services/transfer_queue_manager.dart';
import 'package:homecloud15tb/services/transfer_queue_store.dart';

class _MemoryStore extends TransferQueueStore {
  List<TransferTask> tasks = [];

  @override
  Future<List<TransferTask>> load() async => List.of(tasks);

  @override
  Future<void> save(List<TransferTask> value) async {
    tasks = List.of(value);
  }

  @override
  Future<void> remove(String id) async {
    tasks.removeWhere((task) => task.id == id);
  }
}

class _Gateway implements BackupUploadGateway {
  final List<String> started = [];

  @override
  Future<void> uploadAndVerify({
    required TransferTask task,
    required void Function(int sentBytes, int totalBytes) onProgress,
  }) async {
    started.add(task.id);
    onProgress(task.totalBytes, task.totalBytes);
  }
}

class _Manifest implements BackupManifestWriter {
  final List<BackupManifestEntry> entries = [];

  @override
  Future<void> recordVerified(
    BackupManifestEntry entry, {
    required bool remoteContentVerified,
  }) async {
    if (!remoteContentVerified) throw StateError('Not verified');
    entries.add(entry);
  }
}

Future<void> _waitFor(FutureOr<bool> Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition was not reached');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}


Future<bool> asyncStatusIsFailed(
  TransferQueueManager queue,
  String taskId,
) async {
  final tasks = await queue.list();
  return tasks.any((task) =>
      task.id == taskId && task.status == TransferStatus.failed);
}

void main() {
  test('startup worker attaches persisted backup jobs to shared dispatcher', () async {
    final directory = await Directory.systemTemp.createTemp('backup_worker_');
    try {
      final file = File('${directory.path}/photo.jpg');
      await file.writeAsString('abc');
      final store = _MemoryStore();
      final queue = TransferQueueManager(store: store);
      final now = DateTime.utc(2026, 12, 30);
      final task = TransferTask(
        id: 'backup-1',
        profileId: 'nas',
        sourcePath: file.path,
        remotePath: 'Devices/Phone/Photos/photo.jpg',
        fileName: 'photo.jpg',
        sourceId: 'photo:1',
        sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        kind: TransferKind.backupPhoto,
        priority: TransferPriority.automatic,
        status: TransferStatus.queued,
        totalBytes: 3,
        createdAt: now,
        updatedAt: now,
      );
      await queue.enqueue(task);

      final gateway = _Gateway();
      final manifest = _Manifest();
      final dispatcher = TransferDispatcher(queue: queue);
      final worker = BackupTransferQueueWorker(
        queue: queue,
        dispatcher: dispatcher,
        executor: BackupTransferExecutor(
          gateway: gateway,
          manifest: manifest,
          clock: () => now,
        ),
      );

      await worker.start();
      await _waitFor(() => manifest.entries.isNotEmpty);

      expect(gateway.started, ['backup-1']);
      expect(manifest.entries, hasLength(1));
      expect((await queue.list()).single.status, TransferStatus.completed);
      expect(await queue.runningCount(), 0);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('worker ignores ordinary uploads and leaves them queued', () async {
    final store = _MemoryStore();
    final queue = TransferQueueManager(store: store);
    final now = DateTime.utc(2026, 12, 30);
    await queue.enqueue(TransferTask(
      id: 'manual-1',
      profileId: 'nas',
      sourcePath: '/phone/file.bin',
      remotePath: 'Manual/file.bin',
      fileName: 'file.bin',
      kind: TransferKind.upload,
      status: TransferStatus.queued,
      totalBytes: 10,
      createdAt: now,
      updatedAt: now,
    ));

    final gateway = _Gateway();
    final worker = BackupTransferQueueWorker(
      queue: queue,
      dispatcher: TransferDispatcher(queue: queue),
      executor: BackupTransferExecutor(
        gateway: gateway,
        manifest: _Manifest(),
      ),
    );

    await worker.start();

    expect(gateway.started, isEmpty);
    expect((await queue.list()).single.status, TransferStatus.queued);
  });

  test('startup recovers interrupted backup as paused without re-uploading', () async {
    final directory = await Directory.systemTemp.createTemp('backup_recovery_');
    try {
      final file = File('${directory.path}/photo.jpg');
      await file.writeAsString('abc');
      final store = _MemoryStore();
      final queue = TransferQueueManager(store: store);
      final now = DateTime.utc(2026, 12, 30);
      store.tasks = [
        TransferTask(
          id: 'interrupted-backup',
          profileId: 'nas',
          sourcePath: file.path,
          remotePath: 'Devices/Phone/Photos/photo.jpg',
          fileName: 'photo.jpg',
          sourceId: 'photo:1',
          sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
          kind: TransferKind.backupPhoto,
          priority: TransferPriority.automatic,
          status: TransferStatus.running,
          totalBytes: 3,
          transferredBytes: 2,
          attempts: 1,
          createdAt: now,
          updatedAt: now,
        ),
      ];

      final gateway = _Gateway();
      final worker = BackupTransferQueueWorker(
        queue: queue,
        dispatcher: TransferDispatcher(queue: queue),
        executor: BackupTransferExecutor(
          gateway: gateway,
          manifest: _Manifest(),
          clock: () => now,
        ),
      );

      await worker.start();

      final recovered = (await queue.list()).single;
      expect(recovered.status, TransferStatus.paused);
      expect(recovered.transferredBytes, 2);
      expect(gateway.started, isEmpty);
    } finally {
      await directory.delete(recursive: true);
    }
  });


  test('a throwing error callback cannot escape the background worker', () async {
    final store = _MemoryStore();
    final queue = TransferQueueManager(store: store);
    final now = DateTime.utc(2026, 12, 30);
    await queue.enqueue(TransferTask(
      id: 'backup-error-hook',
      profileId: 'nas',
      sourcePath: '/missing/photo.jpg',
      remotePath: 'Devices/Phone/Photos/photo.jpg',
      fileName: 'photo.jpg',
      sourceId: 'photo:missing',
      sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      kind: TransferKind.backupPhoto,
      priority: TransferPriority.automatic,
      status: TransferStatus.queued,
      totalBytes: 3,
      maxAttempts: 1,
      createdAt: now,
      updatedAt: now,
    ));

    final worker = BackupTransferQueueWorker(
      queue: queue,
      dispatcher: TransferDispatcher(queue: queue),
      executor: BackupTransferExecutor(
        gateway: _Gateway(),
        manifest: _Manifest(),
      ),
      onTaskError: (task, error, stackTrace) {
        throw StateError('telemetry callback failed');
      },
    );

    await worker.start();
    await _waitFor(() => asyncStatusIsFailed(queue, 'backup-error-hook'));

    expect((await queue.list()).single.status, TransferStatus.failed);
    expect(await queue.runningCount(), 0);
  });

}
