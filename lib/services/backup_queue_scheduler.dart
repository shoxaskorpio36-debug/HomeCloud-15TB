import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/backup_folder_binding.dart';
import '../models/backup_settings.dart';
import '../models/transfer_task.dart';
import 'backup_planner.dart';
import 'transfer_queue_manager.dart';

typedef BackupKindResolver = TransferKind Function(BackupPlanItem item);

class BackupQueueResult {
  final int enqueued;
  final int alreadyQueued;

  const BackupQueueResult({
    required this.enqueued,
    required this.alreadyQueued,
  });
}

/// Converts planner-approved local files into durable, low-priority queue
/// records. It deliberately does not attach an executor: remote upload and
/// server-side content verification must be implemented before these jobs run.
class BackupQueueScheduler {
  final TransferQueueManager queue;
  final BackupKindResolver resolveKind;

  const BackupQueueScheduler({
    required this.queue,
    required this.resolveKind,
  });

  Future<BackupQueueResult> enqueueCandidates({
    required Iterable<BackupPlanItem> candidates,
    required String profileId,
    required BackupFolderBinding folderBinding,
  }) async {
    if (profileId.trim().isEmpty) {
      throw ArgumentError.value(profileId, 'profileId', 'Профиль обязателен.');
    }

    if (folderBinding.profileId != profileId) {
      throw ArgumentError('Привязка папок относится к другому профилю хранилища.');
    }

    final existingIds = (await queue.list()).map((task) => task.id).toSet();
    var enqueued = 0;
    var alreadyQueued = 0;

    for (final item in candidates) {
      if (!item.needsUpload) continue;
      final kind = resolveKind(item);
      if (kind != TransferKind.backupPhoto &&
          kind != TransferKind.backupVideo &&
          kind != TransferKind.backupDocument) {
        throw ArgumentError('Для резервной копии разрешены только типы photo/video/document.');
      }

      final fingerprint = item.fingerprint;
      final remotePath = folderBinding.pathForCategory(
        _categoryForKind(kind),
        p.basename(fingerprint.localPath),
      );
      final id = sha256.convert([
        profileId,
        fingerprint.sourceId,
        fingerprint.sha256,
        remotePath,
      ].join('\n').codeUnits).toString();

      if (!existingIds.add(id)) {
        alreadyQueued++;
        continue;
      }

      final now = DateTime.now().toUtc();
      final name = p.basename(remotePath);
      if (name.isEmpty || name == '.' || name == '..') {
        throw ArgumentError('Не удалось определить безопасное имя файла назначения.');
      }

      try {
        await queue.enqueue(TransferTask(
          id: id,
          profileId: profileId,
          sourcePath: fingerprint.localPath,
          remotePath: remotePath,
          fileName: name,
          kind: kind,
          priority: TransferPriority.automatic,
          status: TransferStatus.queued,
          totalBytes: fingerprint.sizeBytes,
          createdAt: now,
          updatedAt: now,
        ));
        enqueued++;
      } on StateError {
        // Another scan may have inserted the same deterministic task after
        // this scan read the queue. Treat only a confirmed ID collision as a
        // duplicate; propagate every unrelated queue failure.
        final racedIds = (await queue.list()).map((task) => task.id).toSet();
        if (!racedIds.contains(id)) rethrow;
        existingIds.add(id);
        alreadyQueued++;
      }
    }

    return BackupQueueResult(enqueued: enqueued, alreadyQueued: alreadyQueued);
  }

  BackupCategory _categoryForKind(TransferKind kind) => switch (kind) {
        TransferKind.backupPhoto => BackupCategory.photos,
        TransferKind.backupVideo => BackupCategory.videos,
        TransferKind.backupDocument => BackupCategory.documents,
        _ => throw ArgumentError('Тип передачи не относится к резервной копии.'),
      };
}
