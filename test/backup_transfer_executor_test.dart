import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/backup_manifest_entry.dart';
import 'package:homecloud15tb/models/transfer_task.dart';
import 'package:homecloud15tb/services/backup_manifest_store.dart';
import 'package:homecloud15tb/services/backup_transfer_executor.dart';

class _FakeGateway implements BackupUploadGateway {
  int calls = 0;
  bool shouldFail = false;
  Future<void> Function()? onUpload;
  List<int>? progressEvents;

  @override
  Future<void> uploadAndVerify({
    required TransferTask task,
    required void Function(int sentBytes, int totalBytes) onProgress,
  }) async {
    calls++;
    for (final sent in progressEvents ?? [task.totalBytes]) {
      onProgress(sent, task.totalBytes);
    }
    await onUpload?.call();
    if (shouldFail) throw StateError('Remote verification failed');
  }
}

class _ProgressTotalMismatchGateway implements BackupUploadGateway {
  @override
  Future<void> uploadAndVerify({
    required TransferTask task,
    required void Function(int sentBytes, int totalBytes) onProgress,
  }) async {
    onProgress(task.totalBytes, 0);
  }
}

class _FakeManifest implements BackupManifestWriter {
  final List<BackupManifestEntry> entries = [];

  @override
  Future<void> recordVerified(
    BackupManifestEntry entry, {
    required bool remoteContentVerified,
  }) async {
    if (!remoteContentVerified) {
      throw StateError('Remote content was not verified');
    }
    entries.add(entry);
  }
}

void main() {
  late Directory directory;
  late File source;
  late _FakeGateway gateway;
  late _FakeManifest manifest;
  late BackupTransferExecutor executor;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('homecloud_backup_executor_');
    source = File('${directory.path}/photo.jpg');
    await source.writeAsString('abc');
    gateway = _FakeGateway();
    manifest = _FakeManifest();
    executor = BackupTransferExecutor(
      gateway: gateway,
      manifest: manifest,
      clock: () => DateTime.utc(2026, 12, 30),
    );
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  TransferTask task({
    TransferKind kind = TransferKind.backupPhoto,
    String? sha256 =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  }) => TransferTask(
        id: 'backup-task-1',
        profileId: 'nas-profile',
        sourcePath: source.path,
        remotePath: 'Devices/Phone_A/Photos/photo.jpg',
        fileName: 'photo.jpg',
        sourceId: 'photo:123',
        sha256: sha256,
        kind: kind,
        priority: TransferPriority.automatic,
        status: TransferStatus.running,
        totalBytes: 3,
        createdAt: DateTime.utc(2026, 12, 30),
        updatedAt: DateTime.utc(2026, 12, 30),
      );

  test('records manifest only after verified upload and stable source check', () async {
    final progress = <int>[];

    await executor.execute(task(), (bytes) async => progress.add(bytes));

    expect(gateway.calls, 1);
    expect(progress, [3]);
    expect(manifest.entries, hasLength(1));
    expect(manifest.entries.single.profileId, 'nas-profile');
    expect(manifest.entries.single.sourceId, 'photo:123');
    expect(manifest.entries.single.sha256,
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    expect(manifest.entries.single.sizeBytes, 3);
    expect(manifest.entries.single.remotePath,
        'Devices/Phone_A/Photos/photo.jpg');
    expect(manifest.entries.single.verifiedAt, DateTime.utc(2026, 12, 30));
  });

  test('keeps persisted progress monotonic when gateway reports a restarted offset', () async {
    gateway.progressEvents = [2, 1, 3, 0];
    final progress = <int>[];

    await executor.execute(task(), (bytes) async => progress.add(bytes));

    expect(progress, [2, 3]);
    expect(manifest.entries, hasLength(1));
  });

  test('rejects gateway progress outside the task byte range', () async {
    gateway.progressEvents = [4];

    await expectLater(
      executor.execute(task(), (_) async {}),
      throwsA(isA<StateError>()),
    );

    expect(manifest.entries, isEmpty);
  });

  test('does not record manifest when persisted progress update fails', () async {
    gateway.progressEvents = [1, 2, 3];

    await expectLater(
      executor.execute(task(), (bytes) async {
        if (bytes == 2) throw StateError('Queue persistence failed');
      }),
      throwsA(isA<StateError>()),
    );

    expect(gateway.calls, 1);
    expect(manifest.entries, isEmpty);
  });

  test('rejects a gateway progress total that differs from the source size', () async {
    gateway.progressEvents = [3];
    gateway.onUpload = () async {
      // The fake emits an inconsistent total directly to exercise the guard.
    };

    final mismatchedGateway = _ProgressTotalMismatchGateway();
    final mismatchedExecutor = BackupTransferExecutor(
      gateway: mismatchedGateway,
      manifest: manifest,
    );

    await expectLater(
      mismatchedExecutor.execute(task(), (_) async {}),
      throwsA(isA<StateError>()),
    );

    expect(manifest.entries, isEmpty);
  });

  test('does not contact server when source fingerprint differs from queued hash', () async {
    await expectLater(
      executor.execute(task(sha256: '0' * 64), (_) async {}),
      throwsA(isA<StateError>()),
    );

    expect(gateway.calls, 0);
    expect(manifest.entries, isEmpty);
  });

  test('does not record manifest when source changes during remote upload', () async {
    gateway.onUpload = () async {
      await source.writeAsString('changed');
    };

    await expectLater(
      executor.execute(task(), (_) async {}),
      throwsA(isA<StateError>()),
    );

    expect(gateway.calls, 1);
    expect(manifest.entries, isEmpty);
  });

  test('does not record manifest when remote upload verification fails', () async {
    gateway.shouldFail = true;

    await expectLater(
      executor.execute(task(), (_) async {}),
      throwsA(isA<StateError>()),
    );

    expect(gateway.calls, 1);
    expect(manifest.entries, isEmpty);
  });

  test('rejects ordinary upload tasks', () async {
    await expectLater(
      executor.execute(task(kind: TransferKind.upload), (_) async {}),
      throwsArgumentError,
    );

    expect(gateway.calls, 0);
    expect(manifest.entries, isEmpty);
  });
}
