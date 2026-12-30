import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/transfer_task.dart';

void main() {
  test('transfer task survives JSON round trip', () {
    final created = DateTime.utc(2026, 12, 28, 12);
    final task = TransferTask(
      id: 'task-1',
      profileId: 'home-nas',
      sourcePath: '/phone/DCIM/photo.jpg',
      remotePath: '/Backup/photo.jpg',
      fileName: 'photo.jpg',
      sourceId: 'photo:123',
      sha256: 'a' * 64,
      kind: TransferKind.backupPhoto,
      status: TransferStatus.paused,
      totalBytes: 1000,
      transferredBytes: 400,
      attempts: 1,
      createdAt: created,
      updatedAt: created,
    );

    final restored = TransferTask.fromJson(task.toJson());
    expect(restored.id, task.id);
    expect(restored.kind, TransferKind.backupPhoto);
    expect(restored.sourceId, 'photo:123');
    expect(restored.sha256, 'a' * 64);
    expect(restored.status, TransferStatus.paused);
    expect(restored.transferredBytes, 400);
    expect(restored.progress, 0.4);
  });

  test('completed tasks report full progress and terminal state', () {
    final now = DateTime.utc(2026, 12, 28);
    final task = TransferTask(
      id: 'done',
      profileId: 'nas',
      sourcePath: 'a',
      remotePath: 'b',
      fileName: 'a',
      kind: TransferKind.upload,
      status: TransferStatus.completed,
      totalBytes: 0,
      createdAt: now,
      updatedAt: now,
    );
    expect(task.progress, 1);
    expect(task.isTerminal, isTrue);
  });
  test('copyWith can clear completedAt when a task is retried', () {
    final now = DateTime.utc(2026, 12, 29);
    final task = TransferTask(
      id: 'done',
      profileId: 'nas',
      sourcePath: 'a',
      remotePath: 'b',
      fileName: 'a',
      kind: TransferKind.upload,
      status: TransferStatus.completed,
      totalBytes: 100,
      transferredBytes: 100,
      createdAt: now,
      updatedAt: now,
      completedAt: now,
    );

    final retried = task.copyWith(
      status: TransferStatus.queued,
      clearCompletedAt: true,
    );
    expect(retried.completedAt, isNull);
  });

}
