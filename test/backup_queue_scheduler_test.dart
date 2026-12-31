import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/backup_folder_binding.dart';
import 'package:homecloud15tb/models/transfer_task.dart';
import 'package:homecloud15tb/services/backup_file_hasher.dart';
import 'package:homecloud15tb/services/backup_planner.dart';
import 'package:homecloud15tb/services/backup_queue_scheduler.dart';
import 'package:homecloud15tb/services/backup_manifest_store.dart';
import 'package:homecloud15tb/services/transfer_queue_manager.dart';
import 'package:homecloud15tb/services/transfer_queue_store.dart';

class _MemoryQueueStore extends TransferQueueStore {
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

class _EmptyManifest implements BackupManifestRepository {
  @override
  Future<bool> contains({
    required String profileId,
    required String sourceId,
    required String sha256,
    required int sizeBytes,
    required String remotePath,
  }) async => false;
}


BackupFolderBinding _binding(String profileId) => BackupFolderBinding(
  profileId: profileId,
  deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
  deviceRootPath: 'Devices/Phone_A',
  photosPath: 'Devices/Phone_A/Photos',
  videosPath: 'Devices/Phone_A/Videos',
  documentsPath: 'Devices/Phone_A/Documents',
  sharedRootPath: 'Shared',
  sharedPhotosPath: 'Shared/Photos',
  sharedVideosPath: 'Shared/Videos',
  sharedDocumentsPath: 'Shared/Documents',
);

void main() {
  test('queues only candidates as automatic backup tasks and deduplicates scans', () async {
    final queue = TransferQueueManager(store: _MemoryQueueStore());
    final planner = BackupPlanner(manifest: _EmptyManifest());
    final fingerprint = BackupFileFingerprint(
      sourceId: 'photo:1',
      localPath: '/phone/DCIM/photo.jpg',
      sha256: 'a' * 64,
      sizeBytes: 1234,
      lastModified: DateTime.utc(2026, 12, 29),
    );
    final item = await planner.evaluate(
      fingerprint: fingerprint,
      profileId: 'nas-profile',
      remotePath: '/Photos/photo.jpg',
    );
    final scheduler = BackupQueueScheduler(
      queue: queue,
      resolveKind: (_) => TransferKind.backupPhoto,
    );

    final first = await scheduler.enqueueCandidates(
      candidates: [item],
      profileId: 'nas-profile',
      folderBinding: _binding('nas-profile'),
    );
    final second = await scheduler.enqueueCandidates(
      candidates: [item],
      profileId: 'nas-profile',
      folderBinding: _binding('nas-profile'),
    );

    expect(first.enqueued, 1);
    expect(first.alreadyQueued, 0);
    expect(second.enqueued, 0);
    expect(second.alreadyQueued, 1);

    final task = (await queue.list()).single;
    expect(task.kind, TransferKind.backupPhoto);
    expect(task.priority, TransferPriority.automatic);
    expect(task.status, TransferStatus.queued);
    expect(task.sourcePath, '/phone/DCIM/photo.jpg');
    expect(task.remotePath, 'Devices/Phone_A/Photos/photo.jpg');
    expect(task.totalBytes, 1234);
    expect(task.sourceId, 'photo:1');
    expect(task.sha256, 'a' * 64);
  });


  test('same file can be queued independently for different storage profiles', () async {
    final queue = TransferQueueManager(store: _MemoryQueueStore());
    final planner = BackupPlanner(manifest: _EmptyManifest());
    final item = await planner.evaluate(
      profileId: 'nas-one',
      fingerprint: BackupFileFingerprint(
        sourceId: 'photo:shared',
        localPath: '/phone/DCIM/shared.jpg',
        sha256: 'c' * 64,
        sizeBytes: 512,
        lastModified: DateTime.utc(2026, 12, 29),
      ),
      remotePath: '/Photos/shared.jpg',
    );
    final scheduler = BackupQueueScheduler(
      queue: queue,
      resolveKind: (_) => TransferKind.backupPhoto,
    );

    final first = await scheduler.enqueueCandidates(
      candidates: [item],
      profileId: 'nas-one',
      folderBinding: _binding('nas-one'),
    );
    final second = await scheduler.enqueueCandidates(
      candidates: [item],
      profileId: 'nas-two',
      folderBinding: _binding('nas-two'),
    );

    expect(first.enqueued, 1);
    expect(second.enqueued, 1);
    final tasks = await queue.list();
    expect(tasks, hasLength(2));
    expect(tasks.map((task) => task.profileId).toSet(),
        {'nas-one', 'nas-two'});
    expect(tasks.map((task) => task.id).toSet(), hasLength(2));
  });

  test('rejects two source files targeting the same remote name atomically', () async {
    final queue = TransferQueueManager(store: _MemoryQueueStore());
    final planner = BackupPlanner(manifest: _EmptyManifest());
    final first = await planner.evaluate(
      profileId: 'nas',
      fingerprint: BackupFileFingerprint(
        sourceId: 'photo:folder-a:1',
        localPath: '/phone/DCIM/Camera/photo.jpg',
        sha256: '1' * 64,
        sizeBytes: 100,
        lastModified: DateTime.utc(2026, 12, 29),
      ),
      remotePath: '/ignored/photo.jpg',
    );
    final second = await planner.evaluate(
      profileId: 'nas',
      fingerprint: BackupFileFingerprint(
        sourceId: 'photo:folder-b:2',
        localPath: '/phone/Pictures/Imported/photo.jpg',
        sha256: '2' * 64,
        sizeBytes: 200,
        lastModified: DateTime.utc(2026, 12, 29),
      ),
      remotePath: '/ignored/photo.jpg',
    );
    final scheduler = BackupQueueScheduler(
      queue: queue,
      resolveKind: (_) => TransferKind.backupPhoto,
    );

    await expectLater(
      scheduler.enqueueCandidates(
        candidates: [first, second],
        profileId: 'nas',
        folderBinding: _binding('nas'),
      ),
      throwsArgumentError,
    );
    expect(await queue.list(), isEmpty);
  });

  test('rejects non-backup task kinds', () async {
    final queue = TransferQueueManager(store: _MemoryQueueStore());
    final planner = BackupPlanner(manifest: _EmptyManifest());
    final item = await planner.evaluate(
      profileId: 'nas',
      fingerprint: BackupFileFingerprint(
        sourceId: 'doc:1',
        localPath: '/phone/report.pdf',
        sha256: 'b' * 64,
        sizeBytes: 99,
        lastModified: DateTime.utc(2026, 12, 29),
      ),
      remotePath: '/Documents/report.pdf',
    );
    final scheduler = BackupQueueScheduler(
      queue: queue,
      resolveKind: (_) => TransferKind.upload,
    );

    await expectLater(
      scheduler.enqueueCandidates(candidates: [item], profileId: 'nas', folderBinding: _binding('nas')),
      throwsArgumentError,
    );
    expect(await queue.list(), isEmpty);
  });

  test('rejects empty profile identifier', () async {
    final scheduler = BackupQueueScheduler(
      queue: TransferQueueManager(store: _MemoryQueueStore()),
      resolveKind: (_) => TransferKind.backupDocument,
    );
    await expectLater(
      scheduler.enqueueCandidates(candidates: [], profileId: ' ', folderBinding: _binding('valid-profile')),
      throwsArgumentError,
    );
  });
  test('routes automatic backups into the bound device category folders', () async {
    final queue = TransferQueueManager(store: _MemoryQueueStore());
    final planner = BackupPlanner(manifest: _EmptyManifest());
    final fingerprint = BackupFileFingerprint(
      sourceId: 'photo:device-specific',
      localPath: '/phone/DCIM/holiday.jpg',
      sha256: 'd' * 64,
      sizeBytes: 2048,
      lastModified: DateTime.utc(2026, 12, 29),
    );
    final item = await planner.evaluate(
      fingerprint: fingerprint,
      profileId: 'nas-profile',
      remotePath: 'legacy/holiday.jpg',
    );
    final binding = BackupFolderBinding(
      profileId: 'nas-profile',
      deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
      deviceRootPath: 'Devices/Phone_A',
      photosPath: 'Devices/Phone_A/Photos',
      videosPath: 'Devices/Phone_A/Videos',
      documentsPath: 'Devices/Phone_A/Documents',
      sharedRootPath: 'Shared',
      sharedPhotosPath: 'Shared/Photos',
      sharedVideosPath: 'Shared/Videos',
      sharedDocumentsPath: 'Shared/Documents',
    );
    final scheduler = BackupQueueScheduler(
      queue: queue,
      resolveKind: (_) => TransferKind.backupPhoto,
    );
    final result = await scheduler.enqueueCandidates(
      candidates: [item],
      profileId: 'nas-profile',
      folderBinding: binding,
    );
    expect(result.enqueued, 1);
    expect((await queue.list()).single.remotePath,
        'Devices/Phone_A/Photos/holiday.jpg');
  });

  test('rejects a folder binding belonging to another storage profile', () async {
    final binding = BackupFolderBinding(
      profileId: 'other-profile',
      deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
      deviceRootPath: 'Devices/Phone_A',
      photosPath: 'Devices/Phone_A/Photos',
      videosPath: 'Devices/Phone_A/Videos',
      documentsPath: 'Devices/Phone_A/Documents',
      sharedRootPath: 'Shared',
      sharedPhotosPath: 'Shared/Photos',
      sharedVideosPath: 'Shared/Videos',
      sharedDocumentsPath: 'Shared/Documents',
    );
    final scheduler = BackupQueueScheduler(
      queue: TransferQueueManager(store: _MemoryQueueStore()),
      resolveKind: (_) => TransferKind.backupPhoto,
    );
    await expectLater(
      scheduler.enqueueCandidates(
        candidates: [],
        profileId: 'nas-profile',
        folderBinding: binding,
      ),
      throwsArgumentError,
    );
  });



  test('concurrent backup scans deduplicate the same candidate safely', () async {
    final queue = TransferQueueManager(store: _MemoryQueueStore());
    final planner = BackupPlanner(manifest: _EmptyManifest());
    final item = await planner.evaluate(
      profileId: 'nas-profile',
      fingerprint: BackupFileFingerprint(
        sourceId: 'photo:concurrent',
        localPath: '/phone/DCIM/concurrent.jpg',
        sha256: 'e' * 64,
        sizeBytes: 4096,
        lastModified: DateTime.utc(2026, 12, 29),
      ),
      remotePath: '/Photos/concurrent.jpg',
    );
    final scheduler = BackupQueueScheduler(
      queue: queue,
      resolveKind: (_) => TransferKind.backupPhoto,
    );

    final results = await Future.wait([
      scheduler.enqueueCandidates(
        candidates: [item],
        profileId: 'nas-profile',
        folderBinding: _binding('nas-profile'),
      ),
      scheduler.enqueueCandidates(
        candidates: [item],
        profileId: 'nas-profile',
        folderBinding: _binding('nas-profile'),
      ),
    ]);

    expect(results.fold<int>(0, (sum, result) => sum + result.enqueued), 1);
    expect(results.fold<int>(0, (sum, result) => sum + result.alreadyQueued), 1);
    expect(await queue.list(), hasLength(1));
  });
}
