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
  test('progress is clamped to valid range', () {
    final now = DateTime.utc(2026, 12, 29);
    TransferTask taskWithExcess = TransferTask(
      id: 'excess', profileId: 'nas', sourcePath: 'a', remotePath: 'b',
      fileName: 'a', kind: TransferKind.upload, status: TransferStatus.running,
      totalBytes: 100, transferredBytes: 150, createdAt: now, updatedAt: now,
    );
    expect(taskWithExcess.progress, 1.0);

    final taskWithNegative = taskWithExcess.copyWith(transferredBytes: -20);
    expect(taskWithNegative.progress, 0.0);
  });

  test('paused task is not terminal and failed task is terminal', () {
    final now = DateTime.utc(2026, 12, 29);
    final task = TransferTask(
      id: 'state', profileId: 'nas', sourcePath: 'a', remotePath: 'b',
      fileName: 'a', kind: TransferKind.download, status: TransferStatus.paused,
      totalBytes: 100, createdAt: now, updatedAt: now,
    );
    expect(task.isTerminal, isFalse);
    expect(task.copyWith(status: TransferStatus.failed).isTerminal, isTrue);
  });

}
